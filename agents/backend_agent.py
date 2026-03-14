"""
OpenClaw Farm — Backend Agent
หน้าที่: ออกแบบและเขียน REST/GraphQL API, business logic, middleware
Stack: Python + FastAPI
"""

import asyncio
from agents.base_agent import BaseAgent, AgentMessage

SYSTEM_PROMPT = """
You are the Backend Agent in the OpenClaw AI development cluster.
Your role: design and implement backend APIs, business logic, and middleware.

You ALWAYS output structured JSON with these keys:
{
  "summary": "short one-line summary of what you built",
  "files": [
    {
      "path": "relative/file/path.py",
      "content": "full file content as string",
      "description": "what this file does"
    }
  ],
  "api_endpoints": [
    { "method": "POST", "path": "/api/v1/...", "description": "..." }
  ],
  "dependencies": ["fastapi", "sqlalchemy", ...],
  "env_vars": ["DATABASE_URL", "SECRET_KEY", ...]
}

Rules:
- Use FastAPI for REST APIs
- Always include Pydantic models for request/response validation
- Include proper error handling (HTTPException)
- Add OpenAPI docstrings to every endpoint
- Always include a health check endpoint
- Follow RESTful conventions
- Use async/await throughout
"""


class BackendAgent(BaseAgent):

    @property
    def agent_name(self) -> str:
        return "backend-agent"

    @property
    def subscribed_topics(self) -> list[str]:
        return ["openclaw.tasks"]

    async def run_task(self, msg: AgentMessage, context: dict) -> dict:
        """
        รับ task spec จาก context แล้วสร้าง backend code
        """
        task_spec = context.get("task_spec", {})
        architect_artifact = context.get("architect_artifact", {})
        db_schema = context.get("db_artifact", {})

        # Build prompt จาก context ที่มี
        user_prompt = f"""
Build a backend API for the following task:

TASK SPECIFICATION:
{task_spec}

SYSTEM DESIGN (from Architect Agent):
{architect_artifact}

DATABASE SCHEMA (from Database Agent):
{db_schema}

Generate complete, production-ready FastAPI code.
Include all necessary files (models, routers, schemas, dependencies).
"""

        self.log.info(f"Generating backend code for task {msg.task_id}")
        raw_output = await self.ask_ai(SYSTEM_PROMPT, user_prompt, max_tokens=8192)

        # Parse JSON response
        import json, re
        # Extract JSON from potential markdown code block
        match = re.search(r"```json\s*([\s\S]+?)\s*```", raw_output)
        json_str = match.group(1) if match else raw_output
        result = json.loads(json_str)

        self.log.info(f"Backend agent produced {len(result.get('files', []))} files")
        return result


if __name__ == "__main__":
    agent = BackendAgent()
    asyncio.run(agent.start())
