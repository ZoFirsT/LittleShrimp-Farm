"""
╔══════════════════════════════════════════════════════════════════════════════╗
║  OPENCLAW FARM — PROMPT REGISTRY                                            ║
║  Central registry สำหรับทุก agent system prompt                             ║
║  Usage: from prompts import PROMPTS; prompt = PROMPTS["backend-agent"]      ║
╚══════════════════════════════════════════════════════════════════════════════╝
"""

from .p01_orchestrator import MASTER_ORCHESTRATOR_SYSTEM
from .p02_architect     import ARCHITECT_SYSTEM
from .p03_database      import DATABASE_SYSTEM
from .p04_backend       import BACKEND_SYSTEM
from .p05_frontend      import FRONTEND_SYSTEM
from .p06_security      import SECURITY_SYSTEM
from .p07_qa_devops_aiml import QA_SYSTEM, DEVOPS_SYSTEM, AIML_SYSTEM
from .p08_review_docs_perf_ux import (
    CODE_REVIEW_SYSTEM,
    DOCS_SYSTEM,
    PERFORMANCE_SYSTEM,
    UX_SYSTEM,
)

# ─────────────────────────────────────────
# Registry — agent_name → system prompt
# ─────────────────────────────────────────
PROMPTS: dict[str, str] = {
    "orchestrator":       MASTER_ORCHESTRATOR_SYSTEM,
    "architect-agent":    ARCHITECT_SYSTEM,
    "database-agent":     DATABASE_SYSTEM,
    "backend-agent":      BACKEND_SYSTEM,
    "frontend-agent":     FRONTEND_SYSTEM,
    "security-agent":     SECURITY_SYSTEM,
    "qa-agent":           QA_SYSTEM,
    "devops-agent":       DEVOPS_SYSTEM,
    "aiml-agent":         AIML_SYSTEM,
    "code-review-agent":  CODE_REVIEW_SYSTEM,
    "docs-agent":         DOCS_SYSTEM,
    "performance-agent":  PERFORMANCE_SYSTEM,
    "ux-agent":           UX_SYSTEM,
}

# ─────────────────────────────────────────
# Agent metadata
# ─────────────────────────────────────────
AGENT_META: dict[str, dict] = {
    "orchestrator": {
        "display_name":  "Master Orchestrator",
        "stack":         "TypeScript",
        "model":         "claude-opus-4-6",    # ต้องการ reasoning สูง
        "max_tokens":    2048,
        "temperature":   0.1,                  # deterministic planning
        "role":          "Engineering Manager + Tech Lead",
        "subscribes_to": ["openclaw-tasks", "openclaw-alerts"],
        "publishes_to":  ["openclaw-tasks"],
        "runs_in_order": None,                 # first — triggered by human
    },
    "architect-agent": {
        "display_name":  "Architect",
        "stack":         "Python",
        "model":         "claude-opus-4-6",    # complex reasoning
        "max_tokens":    4096,
        "temperature":   0.2,
        "role":          "Senior Software Architect",
        "subscribes_to": ["openclaw-tasks"],
        "publishes_to":  ["openclaw-artifacts"],
        "runs_in_order": 1,                    # always first
        "required_for":  "all feature tasks",
    },
    "database-agent": {
        "display_name":  "Database Engineer",
        "stack":         "TypeScript",
        "model":         "claude-sonnet-4-6",  # good enough for SQL
        "max_tokens":    4096,
        "temperature":   0.0,                  # deterministic SQL
        "role":          "Senior Database Engineer",
        "subscribes_to": ["openclaw-tasks"],
        "publishes_to":  ["openclaw-artifacts"],
        "runs_in_order": 2,
        "depends_on":    ["architect-agent"],
    },
    "backend-agent": {
        "display_name":  "Backend Engineer",
        "stack":         "Python",
        "model":         "claude-sonnet-4-6",
        "max_tokens":    8192,
        "temperature":   0.1,
        "role":          "Senior Backend Engineer",
        "subscribes_to": ["openclaw-tasks"],
        "publishes_to":  ["openclaw-artifacts"],
        "runs_in_order": 3,
        "depends_on":    ["architect-agent", "database-agent"],
        "can_parallel_with": ["frontend-agent"],
    },
    "frontend-agent": {
        "display_name":  "Frontend Engineer",
        "stack":         "Python",
        "model":         "claude-sonnet-4-6",
        "max_tokens":    8192,
        "temperature":   0.1,
        "role":          "Senior Frontend Engineer",
        "subscribes_to": ["openclaw-tasks"],
        "publishes_to":  ["openclaw-artifacts"],
        "runs_in_order": 3,
        "depends_on":    ["architect-agent"],
        "can_parallel_with": ["backend-agent"],
    },
    "security-agent": {
        "display_name":  "Security Engineer",
        "stack":         "Go",
        "model":         "claude-sonnet-4-6",
        "max_tokens":    4096,
        "temperature":   0.0,                  # deterministic security analysis
        "role":          "Senior Application Security Engineer",
        "subscribes_to": ["openclaw-reviews"],
        "publishes_to":  ["openclaw-reviews", "openclaw-alerts"],
        "runs_in_order": 4,
        "depends_on":    ["backend-agent", "frontend-agent"],
        "can_parallel_with": ["qa-agent"],
        "can_block_merge":   True,
    },
    "qa-agent": {
        "display_name":  "QA Engineer",
        "stack":         "TypeScript",
        "model":         "claude-sonnet-4-6",
        "max_tokens":    8192,
        "temperature":   0.1,
        "role":          "Senior SDET",
        "subscribes_to": ["openclaw-reviews"],
        "publishes_to":  ["openclaw-reviews"],
        "runs_in_order": 4,
        "depends_on":    ["backend-agent", "frontend-agent"],
        "can_parallel_with": ["security-agent"],
    },
    "devops-agent": {
        "display_name":  "DevOps Engineer",
        "stack":         "Go",
        "model":         "claude-sonnet-4-6",
        "max_tokens":    4096,
        "temperature":   0.0,
        "role":          "Senior DevOps / Platform Engineer",
        "subscribes_to": ["openclaw-tasks"],
        "publishes_to":  ["openclaw-artifacts"],
        "runs_in_order": 3,                    # parallel with backend/frontend
        "can_parallel_with": ["backend-agent", "frontend-agent"],
    },
    "aiml-agent": {
        "display_name":  "AI/ML Engineer",
        "stack":         "Python",
        "model":         "claude-opus-4-6",    # needs AI knowledge
        "max_tokens":    4096,
        "temperature":   0.2,
        "role":          "Senior ML Engineer",
        "subscribes_to": ["openclaw-tasks"],
        "publishes_to":  ["openclaw-artifacts"],
        "runs_in_order": 3,
        "optional":      True,                 # only called when AI feature needed
    },
    "code-review-agent": {
        "display_name":  "Code Reviewer",
        "stack":         "Python",
        "model":         "claude-opus-4-6",    # needs deep code understanding
        "max_tokens":    4096,
        "temperature":   0.1,
        "role":          "Staff Engineer / Principal Reviewer",
        "subscribes_to": ["openclaw-artifacts"],
        "publishes_to":  ["openclaw-reviews"],
        "runs_in_order": 4,
        "depends_on":    ["backend-agent", "frontend-agent"],
        "can_parallel_with": ["security-agent", "qa-agent"],
        "can_block_merge":   True,
    },
    "docs-agent": {
        "display_name":  "Technical Writer",
        "stack":         "TypeScript",
        "model":         "claude-sonnet-4-6",
        "max_tokens":    4096,
        "temperature":   0.3,                  # slightly creative for writing
        "role":          "Senior Technical Writer",
        "subscribes_to": ["openclaw-artifacts"],
        "publishes_to":  ["openclaw-artifacts"],
        "runs_in_order": 5,                    # always last
        "depends_on":    ["code-review-agent"],
    },
    "performance-agent": {
        "display_name":  "Performance Engineer",
        "stack":         "Python",
        "model":         "claude-sonnet-4-6",
        "max_tokens":    4096,
        "temperature":   0.0,
        "role":          "Senior Performance Engineer",
        "subscribes_to": ["openclaw-artifacts"],
        "publishes_to":  ["openclaw-reviews"],
        "runs_in_order": 4,
        "depends_on":    ["qa-agent"],
        "optional":      True,                 # called when performance is a concern
    },
    "ux-agent": {
        "display_name":  "UX Designer",
        "stack":         "Python",
        "model":         "claude-sonnet-4-6",
        "max_tokens":    4096,
        "temperature":   0.2,
        "role":          "Senior Product Designer / UX Engineer",
        "subscribes_to": ["openclaw-artifacts"],
        "publishes_to":  ["openclaw-reviews"],
        "runs_in_order": 4,
        "depends_on":    ["frontend-agent"],
        "can_parallel_with": ["security-agent", "qa-agent"],
    },
}

# ─────────────────────────────────────────
# Helper: get prompt for an agent
# ─────────────────────────────────────────
def get_prompt(agent_name: str) -> str:
    """Return system prompt for given agent name. Raises KeyError if not found."""
    if agent_name not in PROMPTS:
        available = list(PROMPTS.keys())
        raise KeyError(f"Unknown agent: '{agent_name}'. Available: {available}")
    return PROMPTS[agent_name]


def get_meta(agent_name: str) -> dict:
    """Return metadata for given agent name."""
    if agent_name not in AGENT_META:
        raise KeyError(f"No metadata for agent: '{agent_name}'")
    return AGENT_META[agent_name]


def get_model(agent_name: str) -> str:
    """Return the Anthropic model ID to use for this agent."""
    return AGENT_META[agent_name]["model"]


def get_temperature(agent_name: str) -> float:
    """Return temperature setting for this agent."""
    return AGENT_META[agent_name]["temperature"]


def list_agents() -> list[str]:
    """Return list of all agent names."""
    return list(PROMPTS.keys())


def agents_at_order(order: int) -> list[str]:
    """Return agents that run at a given order step (for parallel grouping)."""
    return [
        name for name, meta in AGENT_META.items()
        if meta.get("runs_in_order") == order
    ]


# ─────────────────────────────────────────
# Quick test
# ─────────────────────────────────────────
if __name__ == "__main__":
    print(f"Registered agents: {len(PROMPTS)}")
    for order in range(1, 6):
        agents = agents_at_order(order)
        if agents:
            label = "parallel" if len(agents) > 1 else "sequential"
            print(f"  Order {order} ({label}): {', '.join(agents)}")
    print()
    print("Sampling backend-agent prompt (first 200 chars):")
    print(get_prompt("backend-agent")[:200] + "...")
