/**
 * OpenClaw Farm — Master Orchestrator
 * Stack: TypeScript + Node.js
 * หน้าที่: รับ task → วางแผน → assign subtask → track progress → merge result
 */

import { PubSub, Message } from "@google-cloud/pubsub";
import { createClient, RedisClientType } from "redis";
import Anthropic from "@anthropic-ai/sdk";
import { randomBytes } from "crypto";

// ─────────────────────────────────────────
// Types
// ─────────────────────────────────────────
interface TaskPlan {
  task_id: string;
  description: string;
  subtasks: Subtask[];
  parallel_groups: string[][];  // agents ที่รันพร้อมกันได้
}

interface Subtask {
  id: string;
  agent: string;
  description: string;
  depends_on: string[];  // subtask ids ที่ต้องเสร็จก่อน
  priority: number;
  status: "pending" | "running" | "done" | "failed";
}

interface AgentMessage {
  id: string;
  type: string;
  from_agent: string;
  to_agent: string;
  task_id: string;
  priority: number;
  context_key: string;
  payload: Record<string, unknown>;
  timestamp: string;
}

// ─────────────────────────────────────────
// Orchestrator
// ─────────────────────────────────────────
class MasterOrchestrator {
  private pubsub: PubSub;
  private redis!: RedisClientType;
  private ai: Anthropic;
  private projectId = process.env.GCP_PROJECT_ID ?? "openclaw-farm";

  // Map of active task plans (in-memory + Redis backed)
  private activePlans = new Map<string, TaskPlan>();

  constructor() {
    this.pubsub = new PubSub({ projectId: this.projectId });
    this.ai = new Anthropic();
  }

  async start() {
    // Connect Redis
    this.redis = createClient({ url: process.env.REDIS_URL ?? "redis://localhost:6379" });
    await this.redis.connect();
    console.log("[orchestrator] Redis connected");

    // Subscribe to task results and alerts
    await Promise.all([
      this.listenTopic("openclaw.tasks"),
      this.listenTopic("openclaw.alerts"),
    ]);
  }

  // ── Human input entry point ──────────────
  async submitTask(description: string, requester: string = "human"): Promise<string> {
    const taskId = `task_${randomBytes(6).toString("hex")}`;
    console.log(`[orchestrator] New task ${taskId}: ${description}`);

    // Step 1: Plan using Claude
    const plan = await this.planTask(taskId, description);

    // Step 2: Save context to Redis
    const contextKey = `ctx:${taskId}`;
    await this.redis.setEx(contextKey, 86400, JSON.stringify({
      task_id: taskId,
      description,
      requester,
      plan,
      task_spec: { description, requirements: [] },
      started_at: new Date().toISOString(),
    }));

    // Step 3: Save plan
    this.activePlans.set(taskId, plan);

    // Step 4: Assign first parallel group
    await this.assignNextGroup(taskId, plan, contextKey);

    return taskId;
  }

  // ── AI Planning ─────────────────────────
  private async planTask(taskId: string, description: string): Promise<TaskPlan> {
    const response = await this.ai.messages.create({
      model: "claude-opus-4-6",
      max_tokens: 2048,
      system: `You are the Master Orchestrator of an AI software development cluster.
Given a task, create a detailed execution plan assigning subtasks to specialist agents.

Available agents: architect-agent, database-agent, backend-agent, frontend-agent,
devops-agent, security-agent, qa-agent, aiml-agent, code-review-agent,
docs-agent, performance-agent, ux-agent

Return ONLY valid JSON (no markdown) with this structure:
{
  "task_id": "...",
  "description": "...",
  "subtasks": [
    {
      "id": "st_1",
      "agent": "architect-agent",
      "description": "Design system architecture and ERD",
      "depends_on": [],
      "priority": 1,
      "status": "pending"
    }
  ],
  "parallel_groups": [
    ["st_1"],
    ["st_2", "st_3"],
    ["st_4"]
  ]
}

parallel_groups = groups of subtask IDs that can run simultaneously.
Agents in the same group have no dependencies on each other.`,
      messages: [{
        role: "user",
        content: `Plan this software task: ${description}\nTask ID: ${taskId}`,
      }],
    });

    const planJson = response.content[0].type === "text" ? response.content[0].text : "{}";
    return JSON.parse(planJson) as TaskPlan;
  }

  // ── Assignment ───────────────────────────
  private async assignNextGroup(taskId: string, plan: TaskPlan, contextKey: string) {
    const currentGroup = plan.parallel_groups.find(group =>
      group.some(stId => {
        const st = plan.subtasks.find(s => s.id === stId);
        return st?.status === "pending" && this.allDependenciesDone(st, plan);
      })
    );

    if (!currentGroup) {
      // All done — merge and notify
      await this.mergeFinalResult(taskId, plan);
      return;
    }

    // Assign all agents in this group simultaneously
    await Promise.all(currentGroup.map(stId => {
      const subtask = plan.subtasks.find(s => s.id === stId)!;
      return this.assignSubtask(taskId, subtask, contextKey);
    }));
  }

  private allDependenciesDone(subtask: Subtask, plan: TaskPlan): boolean {
    return subtask.depends_on.every(depId => {
      const dep = plan.subtasks.find(s => s.id === depId);
      return dep?.status === "done";
    });
  }

  private async assignSubtask(taskId: string, subtask: Subtask, contextKey: string) {
    subtask.status = "running";
    const msg: AgentMessage = {
      id: `msg_${randomBytes(6).toString("hex")}`,
      type: "task.assigned",
      from_agent: "orchestrator",
      to_agent: subtask.agent,
      task_id: taskId,
      priority: subtask.priority,
      context_key: contextKey,
      payload: { subtask_id: subtask.id, description: subtask.description },
      timestamp: new Date().toISOString(),
    };

    const topicPath = this.pubsub.topic("openclaw.tasks");
    await topicPath.publishMessage({ data: Buffer.from(JSON.stringify(msg)) });
    console.log(`[orchestrator] Assigned ${subtask.id} → ${subtask.agent}`);
  }

  // ── Event handling ───────────────────────
  private async listenTopic(topicName: string) {
    const subName = `${topicName}.orchestrator`;
    const subscription = this.pubsub.subscription(subName);

    subscription.on("message", async (message: Message) => {
      try {
        const msg: AgentMessage = JSON.parse(message.data.toString());
        await this.handleMessage(msg);
        message.ack();
      } catch (e) {
        console.error("[orchestrator] Failed to handle message", e);
        message.nack();
      }
    });

    console.log(`[orchestrator] Listening on ${subName}`);
  }

  private async handleMessage(msg: AgentMessage) {
    switch (msg.type) {
      case "task.completed":
        await this.onSubtaskCompleted(msg);
        break;
      case "task.failed":
        await this.onSubtaskFailed(msg);
        break;
      case "human.required":
        await this.onHumanRequired(msg);
        break;
    }
  }

  private async onSubtaskCompleted(msg: AgentMessage) {
    const plan = this.activePlans.get(msg.task_id);
    if (!plan) return;

    // Mark subtask done
    const subtask = plan.subtasks.find(s =>
      s.agent === msg.from_agent && s.status === "running"
    );
    if (subtask) subtask.status = "done";

    // Save artifact key to context
    const contextKey = `ctx:${msg.task_id}`;
    const ctx = JSON.parse(await this.redis.get(contextKey) ?? "{}");
    ctx[`${msg.from_agent}_artifact`] = msg.payload.artifact_key;
    await this.redis.setEx(contextKey, 86400, JSON.stringify(ctx));

    // Assign next group
    await this.assignNextGroup(msg.task_id, plan, contextKey);
  }

  private async onSubtaskFailed(msg: AgentMessage) {
    console.error(`[orchestrator] Subtask failed from ${msg.from_agent}: ${JSON.stringify(msg.payload)}`);
    // Publish alert for dashboard
    const alertTopic = this.pubsub.topic("openclaw.alerts");
    await alertTopic.publishMessage({
      data: Buffer.from(JSON.stringify({ ...msg, type: "orchestrator.escalated" })),
    });
  }

  private async onHumanRequired(msg: AgentMessage) {
    console.warn(`[orchestrator] Human input required for task ${msg.task_id}`);
    // Update Redis so dashboard shows the prompt
    const contextKey = `ctx:${msg.task_id}`;
    const ctx = JSON.parse(await this.redis.get(contextKey) ?? "{}");
    ctx.human_required = { agent: msg.from_agent, question: msg.payload.question };
    await this.redis.setEx(contextKey, 86400, JSON.stringify(ctx));
  }

  private async mergeFinalResult(taskId: string, plan: TaskPlan) {
    console.log(`[orchestrator] Task ${taskId} — all subtasks complete, merging results`);
    const contextKey = `ctx:${taskId}`;
    const ctx = JSON.parse(await this.redis.get(contextKey) ?? "{}");
    ctx.status = "completed";
    ctx.completed_at = new Date().toISOString();
    await this.redis.setEx(contextKey, 86400, JSON.stringify(ctx));

    // Notify dashboard
    const alertTopic = this.pubsub.topic("openclaw.alerts");
    await alertTopic.publishMessage({
      data: Buffer.from(JSON.stringify({
        type: "task.all_done",
        task_id: taskId,
        timestamp: new Date().toISOString(),
      })),
    });
  }
}

// ── Entry point ──────────────────────────────
const orchestrator = new MasterOrchestrator();
orchestrator.start().catch(console.error);

export { MasterOrchestrator };
