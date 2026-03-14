"""
╔══════════════════════════════════════════════════════════════════════════════╗
║  OPENCLAW — ROOT AGENT BASE                                                 ║
║  Base class ใหม่ที่รวม:                                                     ║
║    • OWP protocol (token-efficient messaging)                               ║
║    • Shell executor (root access to cluster)                                ║
║    • Auto tool installer (agent ติดตั้ง tool ที่ตัวเองต้องการได้)           ║
╚══════════════════════════════════════════════════════════════════════════════╝
"""

import asyncio
import json
import logging
import os
import signal
from abc import ABC, abstractmethod
from typing import Optional

import redis.asyncio as aioredis
from anthropic import AsyncAnthropic
from google.cloud import pubsub_v1

from .owp import OWPMessage, AGENT_CODES_INV, task_completed, artifact_ready, alert
from .owp_prompt_addon import OWP_ADDON
from .shell_executor import ShellExecutor, ExecResult

log = logging.getLogger(__name__)


class RootAgent(ABC):
    """
    Base class สำหรับทุก agent ใน OpenClaw Farm (version 2 — root-capable).

    ความสามารถใหม่เทียบกับ BaseAgent:
      1. ส่ง/รับ message ผ่าน OWP (ประหยัด token ~75%)
      2. มี self.shell — สั่ง command ได้โดยตรงบน cluster (root access)
      3. มี self.install() — ติดตั้ง tool ที่ต้องการ ณ runtime
      4. System prompt รวม OWP_ADDON อัตโนมัติ
    """

    PROJECT_ID      = os.getenv("GCP_PROJECT_ID", "openclaw-farm")
    REDIS_URL       = os.getenv("REDIS_URL", "redis://redis-svc:6379")
    ANTHROPIC_MODEL = os.getenv("ANTHROPIC_MODEL", "claude-sonnet-4-6")

    def __init__(self):
        self._log   = logging.getLogger(self.agent_code)
        self._running = False

        # AI client
        self.ai     = AsyncAnthropic()

        # Redis
        self.redis: Optional[aioredis.Redis] = None

        # Shell executor — root access
        self.shell  = ShellExecutor(
            redis_url=self.REDIS_URL,
            agent_name=self.agent_code,
        )

        # Pub/Sub
        self._pub   = pubsub_v1.PublisherClient()
        self._sub   = pubsub_v1.SubscriberClient()

        # Graceful shutdown
        for sig in (signal.SIGTERM, signal.SIGINT):
            signal.signal(sig, self._handle_signal)

    # ── Abstract (subclass must implement) ────────────────────
    @property
    @abstractmethod
    def agent_code(self) -> str:
        """3-letter agent code e.g. 'BKD' 'SEC' 'QAT'"""
        ...

    @property
    @abstractmethod
    def subscribed_topics(self) -> list[str]:
        """Pub/Sub topics to listen on."""
        ...

    @property
    @abstractmethod
    def system_prompt(self) -> str:
        """Agent-specific system prompt (OWP_ADDON will be appended automatically)."""
        ...

    @abstractmethod
    async def handle(self, msg: OWPMessage, context: dict) -> Optional[OWPMessage]:
        """
        Main handler. Receives decoded OWP message + Redis context.
        Return an OWPMessage to send as reply, or None if no reply needed.
        """
        ...

    # ── Lifecycle ─────────────────────────────────────────────
    async def start(self):
        self._running = True
        self.redis    = await aioredis.from_url(self.REDIS_URL, decode_responses=True)
        await self._ensure_tools()
        await self._set_status("idle")
        self._log.info(f"{self.agent_code} started")
        await asyncio.gather(*[self._listen(topic) for topic in self.subscribed_topics])

    async def shutdown(self):
        self._running = False
        await self._set_status("offline")
        if self.redis:
            await self.redis.aclose()
        self._log.info(f"{self.agent_code} shutdown")

    # ── Tool installation (called once at startup) ─────────────
    async def _ensure_tools(self):
        """Override to install agent-specific tools."""
        pass

    # ── Pub/Sub listener ──────────────────────────────────────
    async def _listen(self, topic: str):
        sub_name  = f"{topic}--{self.agent_code.lower()}"
        sub_path  = self._sub.subscription_path(self.PROJECT_ID, sub_name)
        loop      = asyncio.get_event_loop()
        self._log.info(f"Listening: {sub_path}")

        def _cb(raw_msg):
            try:
                owp = OWPMessage.decode(raw_msg.data)
                # Filter: only handle messages addressed to this agent or broadcast
                if owp.to not in (self.agent_code, "ALL"):
                    raw_msg.ack()
                    return
                asyncio.run_coroutine_threadsafe(self._dispatch(owp, raw_msg), loop)
            except Exception as e:
                self._log.error(f"Decode failed: {e} | raw={raw_msg.data[:80]}")
                raw_msg.nack()

        fut = self._sub.subscribe(sub_path, callback=_cb)
        while self._running:
            await asyncio.sleep(1)
        fut.cancel()

    async def _dispatch(self, owp: OWPMessage, raw_msg):
        """Load context → handle → publish reply → ack."""
        try:
            await self._set_status("busy")
            self._log.info(f"RX {owp.mtype} from {owp.frm} tid={owp.tid}")

            # Load context from Redis
            ctx = {}
            if owp.ctx:
                raw = await self.redis.get(owp.ctx)
                if raw:
                    ctx = json.loads(raw)

            # Call agent handler
            reply = await self.handle(owp, ctx)

            if reply:
                await self._publish(reply)

            raw_msg.ack()
        except Exception as e:
            self._log.error(f"Handler error: {e}", exc_info=True)
            err_msg = alert(self.agent_code, owp.tid, "high", str(e)[:80])
            await self._publish(err_msg)
            raw_msg.nack()
        finally:
            await self._set_status("idle")

    # ── Publish OWP message ───────────────────────────────────
    async def _publish(self, owp: OWPMessage, topic: str = "openclaw-tasks"):
        """Publish OWP message to Pub/Sub topic."""
        topic_path = self._pub.topic_path(self.PROJECT_ID, topic)
        wire = owp.encode_bytes()
        self._pub.publish(topic_path, wire).result()
        self._log.debug(f"TX {owp.mtype} → {owp.to} [{len(wire)}B]")

    # ── AI call with OWP-aware system prompt ──────────────────
    async def ask_ai(self, user_message: str, max_tokens: int = 4096,
                     temperature: float = 0.1) -> str:
        """
        Call Claude with this agent's system_prompt + OWP_ADDON appended.
        OWP_ADDON teaches the model to output OWP format for inter-agent messages.
        """
        full_system = self.system_prompt + "\n\n" + OWP_ADDON
        resp = await self.ai.messages.create(
            model=self.ANTHROPIC_MODEL,
            max_tokens=max_tokens,
            temperature=temperature,
            system=full_system,
            messages=[{"role": "user", "content": user_message}],
        )
        return resp.content[0].text

    # ── Helpers ───────────────────────────────────────────────
    async def save_artifact(self, task_id: str, content: str | dict, ttl: int = 86400) -> str:
        """Store artifact in Redis. Return the key."""
        key = f"art:{task_id}:{self.agent_code}"
        val = json.dumps(content) if isinstance(content, dict) else content
        await self.redis.setex(key, ttl, val)
        return key

    async def load_artifact(self, key: str) -> str | None:
        return await self.redis.get(key)

    async def get_context(self, task_id: str) -> dict:
        raw = await self.redis.get(f"ctx:{task_id}")
        return json.loads(raw) if raw else {}

    async def update_context(self, task_id: str, updates: dict):
        ctx = await self.get_context(task_id)
        ctx.update(updates)
        await self.redis.setex(f"ctx:{task_id}", 86400, json.dumps(ctx))

    async def _set_status(self, status: str):
        if self.redis:
            await self.redis.setex(f"agent:{self.agent_code}:status", 60, status)

    def _handle_signal(self, *_):
        asyncio.create_task(self.shutdown())


# ──────────────────────────────────────────────────────────────
# Example: DevOps Agent — full cluster control
# ──────────────────────────────────────────────────────────────
from prompts import DEVOPS_SYSTEM  # noqa: E402

class DevOpsAgent(RootAgent):
    """
    DevOps Agent with full root access to the GKE cluster.
    Handles exec.request (XR) messages from any other agent.
    Also performs its own deployments and monitoring.
    """

    @property
    def agent_code(self) -> str:
        return "OPS"

    @property
    def subscribed_topics(self) -> list[str]:
        return ["openclaw-tasks", "openclaw-artifacts"]

    @property
    def system_prompt(self) -> str:
        return DEVOPS_SYSTEM

    async def _ensure_tools(self):
        """Install tools DevOps needs at startup."""
        tools_check = await self.shell.run("which kubectl helm terraform")
        if tools_check.exit_code != 0:
            self._log.info("Installing missing tools...")
            await self.shell.run(
                "curl -sL https://dl.k8s.io/release/stable.txt | "
                "xargs -I{} curl -sLo /usr/local/bin/kubectl "
                "https://dl.k8s.io/release/{}/bin/linux/amd64/kubectl && "
                "chmod +x /usr/local/bin/kubectl"
            )

        # Verify cluster access
        r = await self.shell.kubectl("cluster-info --request-timeout=5s")
        if r.ok:
            self._log.info("Cluster access: OK")
        else:
            self._log.warning(f"Cluster access failed: {r.stderr[:200]}")

    async def handle(self, msg: OWPMessage, context: dict) -> Optional[OWPMessage]:
        mtype = msg.mtype

        if mtype == "XR":
            # Another agent requested a shell command
            return await self._handle_exec_request(msg)

        elif mtype == "TA":
            # Task assigned: deploy something
            return await self._handle_deploy_task(msg, context)

        elif mtype == "AR":
            # Artifact ready: maybe trigger a rolling restart
            art_type = msg.payload.get("t", "")
            if art_type in ("k8s_manifest", "dockerfile"):
                return await self._handle_artifact_deploy(msg)

        return None

    async def _handle_exec_request(self, msg: OWPMessage) -> OWPMessage:
        """Execute a command requested by another agent via XR message."""
        p       = msg.payload
        cmd     = p.get("cmd", "")
        cwd     = p.get("cwd", "/tmp")
        timeout = int(p.get("to", 60))
        sudo    = p.get("su", 0) == 1

        if not cmd:
            return alert("OPS", msg.tid, "medium", "XR missing cmd field")

        # Prepend sudo if requested (agent pod is root anyway, but for scripts)
        full_cmd = f"sudo {cmd}" if sudo else cmd

        self._log.info(f"Executing for {msg.frm}: {cmd[:80]}")
        result = await self.shell.run(full_cmd, cwd=cwd, timeout=timeout, task_id=msg.tid)

        # Store large outputs in Redis
        stdout_key, stderr_key = await self.shell.store_output(result, msg.tid)

        return OWPMessage(
            frm="OPS", to=msg.frm, tid=msg.tid, mtype="XD",
            payload=result.to_owp_payload(stdout_key, stderr_key),
        )

    async def _handle_deploy_task(self, msg: OWPMessage, ctx: dict) -> Optional[OWPMessage]:
        """Handle a deployment task assigned by orchestrator."""
        desc = msg.payload.get("d", "")
        self._log.info(f"Deploy task: {desc}")

        # Get Dockerfile/manifest from context
        art_key = ctx.get("devops_manifest_key") or ctx.get("ARC_artifact")
        if not art_key:
            return alert("OPS", msg.tid, "medium", "no_manifest_in_ctx")

        manifest = await self.load_artifact(art_key)
        if not manifest:
            return alert("OPS", msg.tid, "medium", f"artifact_missing:{art_key}")

        # Apply to cluster
        result = await self.shell.write_and_apply(manifest, task_id=msg.tid)
        art_key = await self.save_artifact(msg.tid, {
            "deploy_result": result.exit_code,
            "stdout": result.stdout[-2000:],
            "stderr": result.stderr[-500:],
        })

        if result.ok:
            return task_completed("OPS", msg.tid, msg.payload.get("st", ""), art_key,
                                  summary="deploy_ok", ctx=msg.ctx)
        else:
            return alert("OPS", msg.tid, "high",
                         f"deploy_failed:rc={result.exit_code};{result.stderr[:60]}")

    async def _handle_artifact_deploy(self, msg: OWPMessage) -> Optional[OWPMessage]:
        """Auto-deploy when a K8s manifest artifact becomes ready."""
        art_key = msg.payload.get("k", "")
        if not art_key:
            return None

        manifest = await self.load_artifact(art_key)
        if not manifest:
            return None

        result = await self.shell.write_and_apply(manifest, task_id=msg.tid)
        self._log.info(f"Auto-deploy rc={result.exit_code}")
        return None


# ──────────────────────────────────────────────────────────────
# Example: Security Agent using shell for real scans
# ──────────────────────────────────────────────────────────────
class SecurityAgentPy(RootAgent):
    """Python version of Security Agent with real tool execution."""

    @property
    def agent_code(self) -> str:
        return "SEC"

    @property
    def subscribed_topics(self) -> list[str]:
        return ["openclaw-reviews"]

    @property
    def system_prompt(self) -> str:
        from prompts import SECURITY_SYSTEM
        return SECURITY_SYSTEM

    async def _ensure_tools(self):
        """Install security scanning tools."""
        self._log.info("Installing security tools...")
        await asyncio.gather(
            self.shell.pip_install("semgrep pip-audit bandit safety"),
            self.shell.npm_install("audit-ci snyk", global_=True),
        )
        self._log.info("Security tools ready")

    async def handle(self, msg: OWPMessage, context: dict) -> Optional[OWPMessage]:
        if msg.mtype != "RQ":
            return None

        art_key = msg.payload.get("art", "")
        code    = await self.load_artifact(art_key) or ""

        # Run all scans concurrently
        scan_results = await asyncio.gather(
            self._semgrep_scan(code, msg.tid),
            self._secret_scan(code, msg.tid),
            self._dep_scan(msg.tid),
            return_exceptions=True,
        )

        semgrep_out = scan_results[0] if not isinstance(scan_results[0], Exception) else ""
        secret_out  = scan_results[1] if not isinstance(scan_results[1], Exception) else ""
        dep_out     = scan_results[2] if not isinstance(scan_results[2], Exception) else ""

        # AI analysis
        report_json = await self._analyze(code, semgrep_out, secret_out, dep_out)
        art_key_out = await self.save_artifact(msg.tid + ":sec", report_json)

        try:
            report = json.loads(report_json) if isinstance(report_json, str) else report_json
        except Exception:
            report = {}

        approved  = report.get("approved_for_merge", True)
        sev_map   = {"CRITICAL": "C", "HIGH": "H", "MEDIUM": "M", "LOW": "L"}
        top_sev   = sev_map.get(report.get("severity", "INFO"), "I")
        issue_cnt = len(report.get("findings", []))

        reply_type = "RA" if approved else "RR"
        return OWPMessage(
            frm="SEC", to="ORC", tid=msg.tid, mtype=reply_type,
            payload=f"art:{art_key_out};sev:{top_sev};iss:{issue_cnt};blk:{0 if approved else 1}",
        )

    async def _semgrep_scan(self, code: str, tid: str) -> str:
        import tempfile, os
        with tempfile.NamedTemporaryFile(mode="w", suffix=".py", delete=False) as f:
            f.write(code)
            tmp = f.name
        try:
            r = await self.shell.run(f"semgrep --config=auto --json {tmp}", task_id=tid, timeout=120)
            return r.stdout
        finally:
            os.unlink(tmp)

    async def _secret_scan(self, code: str, tid: str) -> str:
        import tempfile, os
        with tempfile.NamedTemporaryFile(mode="w", suffix=".py", delete=False) as f:
            f.write(code)
            tmp = f.name
        try:
            r = await self.shell.run(
                f"grep -nE '(password|secret|api.?key|token)\\s*=\\s*[\"\\x27][^\"\\x27]{{4,}}' {tmp}",
                task_id=tid,
            )
            return r.stdout or "no_secrets_found"
        finally:
            os.unlink(tmp)

    async def _dep_scan(self, tid: str) -> str:
        r = await self.shell.run("pip-audit --format=json 2>/dev/null || echo '{}'", task_id=tid, timeout=60)
        return r.stdout

    async def _analyze(self, code: str, semgrep: str, secrets: str, deps: str) -> str:
        prompt = (
            f"SEMGREP:\n{semgrep[:1000]}\nSECRETS:\n{secrets[:500]}\n"
            f"DEPS:\n{deps[:500]}\nCODE:\n{code[:2000]}"
        )
        return await self.ask_ai(prompt, max_tokens=2048, temperature=0.0)
