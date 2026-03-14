"""
OpenClaw Farm — Base Agent
ทุก agent ต้อง inherit class นี้และ implement method run_task()
"""

import asyncio
import json
import logging
import os
import signal
import uuid
from abc import ABC, abstractmethod
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any, Optional

import redis.asyncio as aioredis
from anthropic import AsyncAnthropic
from google.cloud import pubsub_v1
from google.protobuf import json_format

logging.basicConfig(level=logging.INFO, format="%(asctime)s [%(name)s] %(levelname)s: %(message)s")


# ──────────────────────────────────────────────
# Message schema
# ──────────────────────────────────────────────
@dataclass
class AgentMessage:
    id: str = field(default_factory=lambda: f"msg_{uuid.uuid4().hex[:12]}")
    type: str = ""           # task.assigned | task.completed | artifact.ready | etc.
    from_agent: str = ""
    to_agent: str = ""
    task_id: str = ""
    priority: int = 3        # 1=critical 2=high 3=normal
    context_key: str = ""    # Redis key ที่เก็บ full context
    payload: dict = field(default_factory=dict)
    timestamp: str = field(default_factory=lambda: datetime.now(timezone.utc).isoformat())

    def to_json(self) -> bytes:
        return json.dumps(self.__dict__).encode("utf-8")

    @classmethod
    def from_json(cls, data: bytes) -> "AgentMessage":
        d = json.loads(data)
        msg = cls(**{k: v for k, v in d.items() if k in cls.__dataclass_fields__})
        return msg


# ──────────────────────────────────────────────
# Base Agent
# ──────────────────────────────────────────────
class BaseAgent(ABC):
    """
    Parent class สำหรับทุก agent ใน OpenClaw cluster

    Override method:
      - agent_name: str property
      - subscribed_topics: list[str] — topics ที่ agent นี้ subscribe
      - run_task(msg, context) -> dict  — main logic
    """

    # ── config ──
    PROJECT_ID     = os.getenv("GCP_PROJECT_ID", "openclaw-farm")
    REDIS_URL      = os.getenv("REDIS_URL", "redis://localhost:6379")
    ANTHROPIC_MODEL= os.getenv("ANTHROPIC_MODEL", "claude-opus-4-6")

    def __init__(self):
        self.log = logging.getLogger(self.agent_name)
        self._running = False

        # Anthropic client (shared)
        self.ai = AsyncAnthropic()

        # Redis async client
        self.redis: Optional[aioredis.Redis] = None

        # Pub/Sub clients
        self._publisher = pubsub_v1.PublisherClient()
        self._subscriber = pubsub_v1.SubscriberClient()

        # Graceful shutdown
        signal.signal(signal.SIGTERM, self._handle_sigterm)
        signal.signal(signal.SIGINT, self._handle_sigterm)

    # ── abstract ──
    @property
    @abstractmethod
    def agent_name(self) -> str:
        """ชื่อ agent เช่น 'backend-agent' 'frontend-agent'"""
        ...

    @property
    @abstractmethod
    def subscribed_topics(self) -> list[str]:
        """Pub/Sub topics ที่ agent นี้รับฟัง เช่น ['openclaw.tasks']"""
        ...

    @abstractmethod
    async def run_task(self, msg: AgentMessage, context: dict) -> dict:
        """
        Main logic ของแต่ละ agent
        รับ message + context จาก Redis
        return dict ที่จะกลายเป็น artifact payload
        """
        ...

    # ── lifecycle ──
    async def start(self):
        self._running = True
        self.redis = await aioredis.from_url(self.REDIS_URL, decode_responses=True)
        await self._set_status("idle")
        self.log.info(f"[{self.agent_name}] started — subscribing to {self.subscribed_topics}")

        # Subscribe to all topics concurrently
        tasks = [self._listen_topic(topic) for topic in self.subscribed_topics]
        await asyncio.gather(*tasks)

    async def shutdown(self):
        self._running = False
        await self._set_status("offline")
        if self.redis:
            await self.redis.aclose()
        self.log.info(f"[{self.agent_name}] shutdown complete")

    # ── Pub/Sub listener ──
    async def _listen_topic(self, topic: str):
        sub_path = self._subscriber.subscription_path(
            self.PROJECT_ID, f"{topic}.{self.agent_name}"
        )
        self.log.info(f"Listening on {sub_path}")

        loop = asyncio.get_event_loop()

        def callback(pubsub_msg):
            try:
                msg = AgentMessage.from_json(pubsub_msg.data)
                # Only handle messages addressed to this agent or broadcast
                if msg.to_agent not in (self.agent_name, "broadcast", ""):
                    pubsub_msg.ack()
                    return
                asyncio.run_coroutine_threadsafe(self._handle_message(msg, pubsub_msg), loop)
            except Exception as e:
                self.log.error(f"Failed to parse message: {e}")
                pubsub_msg.nack()

        future = self._subscriber.subscribe(sub_path, callback=callback)
        while self._running:
            await asyncio.sleep(1)
        future.cancel()

    async def _handle_message(self, msg: AgentMessage, pubsub_msg):
        """Wrapper: load context → run_task → publish result"""
        try:
            await self._set_status("busy")
            self.log.info(f"Handling task_id={msg.task_id} type={msg.type}")

            # Load context from Redis
            context = {}
            if msg.context_key:
                raw = await self.redis.get(msg.context_key)
                if raw:
                    context = json.loads(raw)

            # Run the agent's main logic
            result = await self.run_task(msg, context)

            # Save artifact back to Redis
            artifact_key = f"artifact:{msg.task_id}:{self.agent_name}"
            await self.redis.setex(artifact_key, 86400, json.dumps(result))

            # Publish completion event
            await self.publish("openclaw.tasks", AgentMessage(
                type="task.completed",
                from_agent=self.agent_name,
                to_agent="orchestrator",
                task_id=msg.task_id,
                context_key=msg.context_key,
                payload={"artifact_key": artifact_key, "summary": result.get("summary", "")},
            ))

            pubsub_msg.ack()
        except Exception as e:
            self.log.error(f"Task failed: {e}", exc_info=True)
            await self.publish("openclaw.alerts", AgentMessage(
                type="task.failed",
                from_agent=self.agent_name,
                to_agent="orchestrator",
                task_id=msg.task_id,
                payload={"error": str(e)},
            ))
            pubsub_msg.nack()
        finally:
            await self._set_status("idle")

    # ── publish helper ──
    async def publish(self, topic: str, msg: AgentMessage):
        topic_path = self._publisher.topic_path(self.PROJECT_ID, topic)
        future = self._publisher.publish(topic_path, msg.to_json())
        future.result()  # wait for ack
        self.log.debug(f"Published {msg.type} → {topic}")

    # ── Anthropic AI call helper ──
    async def ask_ai(self, system_prompt: str, user_message: str, max_tokens: int = 4096) -> str:
        """Helper สำหรับ call Claude API พร้อม error handling"""
        response = await self.ai.messages.create(
            model=self.ANTHROPIC_MODEL,
            max_tokens=max_tokens,
            system=system_prompt,
            messages=[{"role": "user", "content": user_message}],
        )
        return response.content[0].text

    # ── Redis helpers ──
    async def _set_status(self, status: str):
        if self.redis:
            await self.redis.setex(f"agent:{self.agent_name}:status", 60, status)

    async def get_context(self, task_id: str) -> dict:
        raw = await self.redis.get(f"ctx:{task_id}")
        return json.loads(raw) if raw else {}

    async def save_context(self, task_id: str, data: dict):
        await self.redis.setex(f"ctx:{task_id}", 86400, json.dumps(data))

    def _handle_sigterm(self, *_):
        self.log.info("Received shutdown signal")
        asyncio.create_task(self.shutdown())
