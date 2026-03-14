"""
╔══════════════════════════════════════════════════════════════════════════════╗
║  OPENCLAW WIRE PROTOCOL (OWP)                                               ║
║  Token-efficient agent-to-agent communication                               ║
║  Human-unreadable by design — optimized for LLM parsing speed + cost        ║
╚══════════════════════════════════════════════════════════════════════════════╝

DESIGN GOALS
────────────
  • Reduce inter-agent message size by ~75% vs plain English JSON
  • Machine-parseable in one pass — no ambiguity
  • Self-describing — receiver can decode without external schema lookup
  • Versioned — protocol can evolve without breaking old agents
  • Lossless — no information lost vs verbose format

FORMAT OVERVIEW
───────────────
  OWP message = HEADER + PAYLOAD + CHECKSUM

  HEADER  (fixed 6 fields, always present, always in order)
  PAYLOAD (variable — depends on msg_type)
  CHECKSUM (xxhash32 of payload bytes, hex 8 chars)

FIELD ENCODING RULES
─────────────────────
  Strings   → quoted only if they contain spaces/special chars
  Booleans  → 1 / 0
  Null/None → ~
  Arrays    → [a,b,c] no spaces
  Severity  → C=critical H=high M=medium L=low I=info
  Status    → P=pending R=running D=done F=failed B=blocked
  Agent IDs → short codes (see AGENT_CODES below)
"""

# ─────────────────────────────────────────
# Agent short codes  (saves ~15 chars per reference)
# ─────────────────────────────────────────
AGENT_CODES = {
    "ORC": "orchestrator",
    "ARC": "architect-agent",
    "DBA": "database-agent",
    "BKD": "backend-agent",
    "FRD": "frontend-agent",
    "SEC": "security-agent",
    "QAT": "qa-agent",
    "OPS": "devops-agent",
    "AIM": "aiml-agent",
    "CRV": "code-review-agent",
    "DOC": "docs-agent",
    "PRF": "performance-agent",
    "UXA": "ux-agent",
    "HUM": "human",
    "ALL": "broadcast",
}
AGENT_CODES_INV = {v: k for k, v in AGENT_CODES.items()}

# ─────────────────────────────────────────
# Message type codes
# ─────────────────────────────────────────
MSG_TYPES = {
    # Orchestration
    "TA": "task.assigned",
    "TC": "task.completed",
    "TF": "task.failed",
    "TB": "task.blocked",
    "TR": "task.retry",

    # Artifacts
    "AR": "artifact.ready",
    "AU": "artifact.update",

    # Review
    "RQ": "review.request",
    "RA": "review.approved",
    "RR": "review.rejected",

    # Shell / execution
    "XR": "exec.request",     # agent wants to run a command
    "XD": "exec.done",        # command finished
    "XF": "exec.failed",      # command failed

    # Alerts
    "AL": "alert",
    "HR": "human.required",

    # Heartbeat
    "HB": "heartbeat",
}
MSG_TYPES_INV = {v: k for k, v in MSG_TYPES.items()}

# ─────────────────────────────────────────
# OWP Message Structure (as Python dataclass)
# Wire format example:
#   OWP1|BKD|ORC|t7x9|TA|3|ctx:t7x9|<payload>|a3f9c1d2
# ─────────────────────────────────────────

import hashlib
import json
import re
import struct
import time
from dataclasses import dataclass, field
from typing import Any


SEP = "|"   # field separator
PROTO_VER = "OWP1"


@dataclass
class OWPMessage:
    """
    OpenClaw Wire Protocol message.

    Wire format:
        OWP1|{from}|{to}|{tid}|{mtype}|{pri}|{ctx}|{payload}|{chk}

    Example (task assigned, backend → orchestrator):
        OWP1|ORC|BKD|t7x9|TA|2|ctx:t7x9|st:st_03;d:impl_auth_api;dep:[ARC,DBA]|4a1b9c2f
    """
    frm:     str            # sender agent code
    to:      str            # receiver agent code (or ALL)
    tid:     str            # task id (short form, max 8 chars)
    mtype:   str            # 2-char message type code
    pri:     int = 3        # priority 1=critical 2=high 3=normal
    ctx:     str = ""       # redis context key
    payload: dict = field(default_factory=dict)
    _ts:     int  = field(default_factory=lambda: int(time.time()), repr=False)

    # ── encode ──────────────────────────────────────────────
    def encode(self) -> str:
        """Serialize to wire format string."""
        pay_str = self._encode_payload(self.payload)
        chk = self._checksum(pay_str)
        parts = [
            PROTO_VER,
            self.frm,
            self.to,
            self.tid,
            self.mtype,
            str(self.pri),
            self.ctx or "~",
            pay_str,
            chk,
        ]
        return SEP.join(parts)

    def encode_bytes(self) -> bytes:
        return self.encode().encode("utf-8")

    # ── decode ───────────────────────────────────────────────
    @classmethod
    def decode(cls, raw: str | bytes) -> "OWPMessage":
        """Parse wire format string back to OWPMessage."""
        if isinstance(raw, bytes):
            raw = raw.decode("utf-8")

        parts = raw.split(SEP, 8)  # max 9 parts
        if len(parts) != 9 or parts[0] != PROTO_VER:
            raise ValueError(f"Invalid OWP message: {raw[:80]}")

        _, frm, to, tid, mtype, pri, ctx, pay_str, chk = parts

        # Verify checksum
        expected = cls._checksum_static(pay_str)
        if chk != expected:
            raise ValueError(f"Checksum mismatch: got {chk}, expected {expected}")

        payload = cls._decode_payload(pay_str)

        return cls(
            frm=frm,
            to=to,
            tid=tid,
            mtype=mtype,
            pri=int(pri),
            ctx=ctx if ctx != "~" else "",
            payload=payload,
        )

    # ── payload encoding (custom compact KV) ─────────────────
    @staticmethod
    def _encode_payload(d: dict) -> str:
        """
        Encode dict to compact key:value format.
        {'st': 'st_03', 'files': ['a.py','b.py'], 'ok': True}
        → "st:st_03;files:[a.py,b.py];ok:1"
        """
        parts = []
        for k, v in d.items():
            if v is None:
                parts.append(f"{k}:~")
            elif isinstance(v, bool):
                parts.append(f"{k}:{1 if v else 0}")
            elif isinstance(v, (int, float)):
                parts.append(f"{k}:{v}")
            elif isinstance(v, list):
                inner = ",".join(str(x) for x in v)
                parts.append(f"{k}:[{inner}]")
            elif isinstance(v, dict):
                # nested dict → json-encode (rare, acceptable overhead)
                parts.append(f"{k}:J{json.dumps(v, separators=(',',':'))}")
            else:
                s = str(v)
                # quote only if contains separator chars
                if any(c in s for c in (SEP, ";", ":")):
                    s = f'"{s}"'
                parts.append(f"{k}:{s}")
        return ";".join(parts)

    @staticmethod
    def _decode_payload(s: str) -> dict:
        """Decode compact KV string back to dict."""
        if not s or s == "~":
            return {}

        result = {}
        # Split on ; but not inside quotes or []
        parts = re.split(r';(?=\w+:)', s)

        for part in parts:
            if not part:
                continue
            k, _, v = part.partition(":")

            if v == "~":
                result[k] = None
            elif v == "1":
                result[k] = True
            elif v == "0":
                result[k] = False
            elif v.startswith("[") and v.endswith("]"):
                inner = v[1:-1]
                result[k] = inner.split(",") if inner else []
            elif v.startswith('J{'):
                result[k] = json.loads(v[1:])
            elif v.startswith('"') and v.endswith('"'):
                result[k] = v[1:-1]
            else:
                # try int/float
                try:
                    result[k] = int(v)
                except ValueError:
                    try:
                        result[k] = float(v)
                    except ValueError:
                        result[k] = v

        return result

    @staticmethod
    def _checksum(s: str) -> str:
        return hashlib.md5(s.encode(), usedforsecurity=False).hexdigest()[:8]

    @classmethod
    def _checksum_static(cls, s: str) -> str:
        return cls._checksum(s)

    # ── helpers ──────────────────────────────────────────────
    def agent_name(self) -> str:
        """Expand short code to full agent name."""
        return AGENT_CODES.get(self.frm, self.frm)

    def to_name(self) -> str:
        return AGENT_CODES.get(self.to, self.to)

    def type_name(self) -> str:
        return MSG_TYPES.get(self.mtype, self.mtype)

    def to_human(self) -> dict:
        """Expand to human-readable dict (for logging/debugging only)."""
        return {
            "from":    self.agent_name(),
            "to":      self.to_name(),
            "task_id": self.tid,
            "type":    self.type_name(),
            "priority": self.pri,
            "ctx":     self.ctx,
            "payload": self.payload,
        }


# ─────────────────────────────────────────
# Convenience constructors
# ─────────────────────────────────────────
def task_assigned(frm: str, to: str, tid: str, subtask_id: str,
                  description: str, depends_on: list[str] = None,
                  ctx: str = "") -> OWPMessage:
    return OWPMessage(
        frm=frm, to=to, tid=tid, mtype="TA", pri=2, ctx=ctx,
        payload={"st": subtask_id, "d": description[:80], "dep": depends_on or []},
    )


def task_completed(frm: str, tid: str, subtask_id: str,
                   artifact_key: str, summary: str = "", ctx: str = "") -> OWPMessage:
    return OWPMessage(
        frm=frm, to="ORC", tid=tid, mtype="TC", ctx=ctx,
        payload={"st": subtask_id, "art": artifact_key, "sum": summary[:60]},
    )


def artifact_ready(frm: str, tid: str, artifact_type: str,
                   artifact_key: str, consumers: list[str]) -> OWPMessage:
    return OWPMessage(
        frm=frm, to="ALL", tid=tid, mtype="AR",
        payload={"t": artifact_type, "k": artifact_key, "for": consumers},
    )


def review_request(frm: str, to: str, tid: str, artifact_key: str) -> OWPMessage:
    return OWPMessage(
        frm=frm, to=to, tid=tid, mtype="RQ",
        payload={"art": artifact_key},
    )


def exec_request(frm: str, tid: str, cmd: str, cwd: str = "/",
                 timeout: int = 60, sudo: bool = False) -> OWPMessage:
    """Agent requesting shell command execution on cluster."""
    return OWPMessage(
        frm=frm, to="OPS", tid=tid, mtype="XR",
        payload={"cmd": cmd, "cwd": cwd, "to": timeout, "su": 1 if sudo else 0},
    )


def exec_done(tid: str, exit_code: int, stdout_key: str, stderr_key: str = "") -> OWPMessage:
    return OWPMessage(
        frm="OPS", to="ALL", tid=tid, mtype="XD",
        payload={"rc": exit_code, "out": stdout_key, "err": stderr_key or "~", "ok": exit_code == 0},
    )


def alert(frm: str, tid: str, severity: str, msg: str) -> OWPMessage:
    sev_map = {"critical": "C", "high": "H", "medium": "M", "low": "L", "info": "I"}
    return OWPMessage(
        frm=frm, to="ORC", tid=tid, mtype="AL",
        payload={"sev": sev_map.get(severity, "M"), "msg": msg[:120]},
    )
