"""
╔══════════════════════════════════════════════════════════════════════════════╗
║  OPENCLAW — SHELL EXECUTOR                                                  ║
║  ให้ทุก agent สั่ง shell command, kubectl, apt, pip, docker ได้โดยตรง      ║
║  Root-level access — agent เป็น root บน cluster                             ║
╚══════════════════════════════════════════════════════════════════════════════╝
"""

import asyncio
import json
import os
import re
import shlex
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Optional

import redis.asyncio as aioredis


# ─────────────────────────────────────────
# Allowed command categories + examples
# ─────────────────────────────────────────
ALLOWED_CATEGORIES = {
    # Kubernetes
    "kubectl":   r"^kubectl\s",
    "helm":      r"^helm\s",
    "kustomize": r"^kustomize\s",

    # Google Cloud
    "gcloud":    r"^gcloud\s",
    "gsutil":    r"^gsutil\s",
    "bq":        r"^bq\s",

    # Container
    "docker":    r"^docker\s",
    "docker-compose": r"^docker-compose\s",

    # Package managers
    "apt":       r"^(apt|apt-get)\s",
    "pip":       r"^pip[0-9.]?\s",
    "npm":       r"^(npm|npx)\s",
    "yarn":      r"^yarn\s",
    "go":        r"^go\s",
    "cargo":     r"^cargo\s",

    # System tools
    "shell":     r"^(bash|sh|zsh|fish)\s",
    "files":     r"^(ls|cat|grep|find|cp|mv|mkdir|rm|chmod|chown|tar|zip|unzip|wget|curl)\s",
    "process":   r"^(ps|kill|killall|top|htop|systemctl|service|env|export)\s",
    "network":   r"^(ping|curl|wget|nc|netstat|ss|ip|iptables)\s",
    "text":      r"^(echo|printf|sed|awk|sort|uniq|wc|head|tail|diff|patch)\s",

    # Dev tools
    "git":       r"^git\s",
    "python":    r"^python[0-9.]?\s",
    "node":      r"^node\s",
    "make":      r"^make(\s|$)",
    "terraform": r"^terraform\s",
    "semgrep":   r"^semgrep\s",

    # Raw shell (for complex piped commands)
    "raw":       r"^(true|false|test\s|\[\s|eval\s|source\s|\.\s)",
}

# Commands ที่ NEVER อนุญาต — ป้องกันความเสียหาย irreversible
BLOCKED_PATTERNS = [
    r"rm\s+-rf\s+/(\s|$)",          # rm -rf /
    r">\s*/dev/sd[a-z]",            # write to raw disk
    r"dd\s+.*of=/dev/sd",           # dd to disk
    r"mkfs\.",                       # format disk
    r":(){ :|:& };:",               # fork bomb
    r"wget.*\|\s*bash",             # remote code execution via pipe
    r"curl.*\|\s*(bash|sh|python)", # remote code execution via pipe
]


@dataclass
class ExecResult:
    exit_code:    int
    stdout:       str
    stderr:       str
    duration_ms:  int
    command:      str
    timed_out:    bool = False

    @property
    def ok(self) -> bool:
        return self.exit_code == 0

    def to_owp_payload(self, stdout_key: str, stderr_key: str) -> str:
        """Return OWP payload string for exec.done message."""
        return f"rc:{self.exit_code};out:{stdout_key};err:{stderr_key or '~'};ok:{1 if self.ok else 0};ms:{self.duration_ms}"


class ShellExecutor:
    """
    Root-capable shell executor.

    Every agent has access to this executor.
    The executor runs commands as root (or via sudo) inside the agent's pod,
    which has a privileged service account with cluster-admin for K8s operations.

    Security model:
      - Blocklist patterns for destructive commands
      - All commands + output stored in Redis audit log
      - Every exec is attributed to the requesting agent
      - Commands run in isolated working directory by default
    """

    WORK_DIR  = Path("/tmp/openclaw-workspace")
    AUDIT_TTL = 86400 * 7  # 7 days

    def __init__(self, redis_url: str = None, agent_name: str = "unknown"):
        self.redis_url  = redis_url or os.getenv("REDIS_URL", "redis://redis-svc:6379")
        self.agent_name = agent_name
        self._redis: Optional[aioredis.Redis] = None
        self.WORK_DIR.mkdir(parents=True, exist_ok=True)

    async def _get_redis(self) -> aioredis.Redis:
        if self._redis is None:
            self._redis = await aioredis.from_url(self.redis_url, decode_responses=True)
        return self._redis

    # ─────────────────────────────────────────
    # Main execute method
    # ─────────────────────────────────────────
    async def run(
        self,
        command:     str,
        cwd:         str  = None,
        timeout:     int  = 60,
        env:         dict = None,
        task_id:     str  = "manual",
        stdin_data:  str  = None,
    ) -> ExecResult:
        """
        Execute a shell command with root privileges.

        Args:
            command:    Shell command string (supports pipes, redirects, etc.)
            cwd:        Working directory (defaults to /tmp/openclaw-workspace)
            timeout:    Seconds before SIGKILL (default 60, max 600)
            env:        Additional environment variables
            task_id:    Task ID for audit logging
            stdin_data: Optional stdin input

        Returns:
            ExecResult with exit_code, stdout, stderr, duration

        Raises:
            PermissionError: if command matches blocked pattern
            TimeoutError:    if command exceeds timeout
        """
        # Validate
        self._validate(command)
        timeout = min(timeout, 600)  # hard cap at 10 minutes
        cwd = cwd or str(self.WORK_DIR)

        # Build environment
        run_env = {
            **os.environ,
            "TERM": "xterm-256color",
            "HOME": "/root",
            "PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
            **(env or {}),
        }

        start = time.monotonic()
        timed_out = False

        try:
            proc = await asyncio.create_subprocess_shell(
                command,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
                stdin=asyncio.subprocess.PIPE if stdin_data else None,
                cwd=cwd,
                env=run_env,
            )

            try:
                stdout_b, stderr_b = await asyncio.wait_for(
                    proc.communicate(stdin_data.encode() if stdin_data else None),
                    timeout=timeout,
                )
            except asyncio.TimeoutError:
                proc.kill()
                await proc.communicate()
                stdout_b, stderr_b = b"", b"[TIMEOUT]"
                timed_out = True

        except FileNotFoundError as e:
            stdout_b = b""
            stderr_b = f"Command not found: {e}".encode()
            proc = type("P", (), {"returncode": 127})()

        duration_ms = int((time.monotonic() - start) * 1000)

        result = ExecResult(
            exit_code=proc.returncode if not timed_out else 124,
            stdout=stdout_b.decode("utf-8", errors="replace"),
            stderr=stderr_b.decode("utf-8", errors="replace"),
            duration_ms=duration_ms,
            command=command,
            timed_out=timed_out,
        )

        # Audit log to Redis
        await self._audit(task_id, command, result)

        return result

    # ─────────────────────────────────────────
    # Specialized helpers — agents call these
    # ─────────────────────────────────────────
    async def kubectl(self, args: str, task_id: str = "", **kw) -> ExecResult:
        """Run kubectl command. Agent pod has cluster-admin service account."""
        return await self.run(f"kubectl {args}", task_id=task_id, **kw)

    async def helm(self, args: str, task_id: str = "", **kw) -> ExecResult:
        return await self.run(f"helm {args}", task_id=task_id, **kw)

    async def gcloud(self, args: str, task_id: str = "", **kw) -> ExecResult:
        return await self.run(f"gcloud {args}", task_id=task_id, **kw)

    async def apt_install(self, packages: str, task_id: str = "") -> ExecResult:
        """Install system packages (runs as root)."""
        return await self.run(
            f"apt-get install -y --no-install-recommends {packages}",
            task_id=task_id, timeout=300,
        )

    async def pip_install(self, packages: str, task_id: str = "") -> ExecResult:
        return await self.run(
            f"pip install --quiet {packages}",
            task_id=task_id, timeout=120,
        )

    async def npm_install(self, packages: str, global_: bool = False, task_id: str = "") -> ExecResult:
        flag = "-g" if global_ else ""
        return await self.run(f"npm install --silent {flag} {packages}", task_id=task_id, timeout=120)

    async def write_and_apply(self, yaml_content: str, task_id: str = "") -> ExecResult:
        """Write K8s manifest to temp file and kubectl apply it."""
        with tempfile.NamedTemporaryFile(
            mode="w", suffix=".yaml", dir="/tmp", delete=False
        ) as f:
            f.write(yaml_content)
            tmp_path = f.name
        try:
            return await self.kubectl(f"apply -f {tmp_path}", task_id=task_id)
        finally:
            os.unlink(tmp_path)

    async def scale_deployment(self, name: str, replicas: int,
                               namespace: str = "openclaw", task_id: str = "") -> ExecResult:
        return await self.kubectl(
            f"scale deployment/{name} --replicas={replicas} -n {namespace}",
            task_id=task_id,
        )

    async def get_pod_logs(self, pod_selector: str, namespace: str = "openclaw",
                           lines: int = 100, task_id: str = "") -> ExecResult:
        return await self.kubectl(
            f"logs -l {pod_selector} -n {namespace} --tail={lines} --prefix",
            task_id=task_id, timeout=30,
        )

    async def exec_in_pod(self, pod: str, container_cmd: str,
                          namespace: str = "openclaw", task_id: str = "") -> ExecResult:
        return await self.kubectl(
            f"exec -n {namespace} {pod} -- {container_cmd}",
            task_id=task_id,
        )

    async def rollout_restart(self, resource: str, namespace: str = "openclaw",
                              task_id: str = "") -> ExecResult:
        return await self.kubectl(
            f"rollout restart {resource} -n {namespace}",
            task_id=task_id,
        )

    async def port_forward(self, resource: str, ports: str,
                           namespace: str = "openclaw", task_id: str = "") -> ExecResult:
        """Start port-forward (returns immediately — runs in background)."""
        return await self.run(
            f"kubectl port-forward {resource} {ports} -n {namespace} &",
            task_id=task_id, timeout=5,
        )

    # ─────────────────────────────────────────
    # Store output in Redis (for large outputs)
    # ─────────────────────────────────────────
    async def store_output(self, result: ExecResult, task_id: str) -> tuple[str, str]:
        """
        Store stdout and stderr in Redis. Return (stdout_key, stderr_key).
        Agents reference these keys in OWP messages instead of embedding large output.
        """
        r = await self._get_redis()
        ts = int(time.time())
        stdout_key = f"exec:{task_id}:{ts}:stdout"
        stderr_key = f"exec:{task_id}:{ts}:stderr"

        await r.setex(stdout_key, 3600, result.stdout)  # TTL 1h
        if result.stderr:
            await r.setex(stderr_key, 3600, result.stderr)

        return stdout_key, stderr_key

    # ─────────────────────────────────────────
    # Validation
    # ─────────────────────────────────────────
    def _validate(self, command: str) -> None:
        """Raise PermissionError if command is blocked."""
        cmd_stripped = command.strip()

        # Check blocked patterns first
        for pattern in BLOCKED_PATTERNS:
            if re.search(pattern, cmd_stripped, re.IGNORECASE):
                raise PermissionError(
                    f"Command blocked by safety policy: matches pattern '{pattern}'"
                )

        # Must match at least one allowed category
        for category, pattern in ALLOWED_CATEGORIES.items():
            if re.match(pattern, cmd_stripped, re.IGNORECASE):
                return

        # Allow inline shell syntax (pipes, &&, ||, etc.)
        # If it starts with an allowed command somewhere in a pipeline
        pipeline_cmds = re.split(r'\s*[|&;]\s*', cmd_stripped)
        for sub_cmd in pipeline_cmds:
            sub_cmd = sub_cmd.strip()
            if not sub_cmd:
                continue
            for category, pattern in ALLOWED_CATEGORIES.items():
                if re.match(pattern, sub_cmd, re.IGNORECASE):
                    return

        raise PermissionError(
            f"Command not in allowed list. First token: '{cmd_stripped.split()[0]}'. "
            f"Allowed categories: {list(ALLOWED_CATEGORIES.keys())}"
        )

    # ─────────────────────────────────────────
    # Audit log
    # ─────────────────────────────────────────
    async def _audit(self, task_id: str, command: str, result: ExecResult) -> None:
        """Append exec record to Redis audit log. Never fails — best effort."""
        try:
            r = await self._get_redis()
            record = json.dumps({
                "ts":        int(time.time()),
                "agent":     self.agent_name,
                "task_id":   task_id,
                "cmd":       command[:500],
                "rc":        result.exit_code,
                "ms":        result.duration_ms,
                "timed_out": result.timed_out,
                "ok":        result.ok,
            })
            await r.lpush("audit:exec", record)
            await r.ltrim("audit:exec", 0, 9999)  # keep last 10k records
            await r.expire("audit:exec", self.AUDIT_TTL)
        except Exception:
            pass  # audit failure must never crash the agent
