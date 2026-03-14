<div align="center">
  <h1>LittleShrimp Farm</h1>
  <h3>Autonomous AI Agent Cluster for Enterprise Software Engineering</h3>
</div>

---

> **LittleShrimp Farm** is an advanced multi-agent software engineering system that operates as a fully autonomous development team. Comprising 13 specialized AI agents with root-level access to a GKE cluster, the system leverages the proprietary **OWP (OpenClaw Wire Protocol)** to achieve **75% token savings** while maintaining deterministic orchestration and bare-metal operational control.

## Project Name & Description

| Attribute | Details |
|-----------|---------|
| **Project Name** | LittleShrimp Farm |
| **Codename** | OpenClaw |
| **Type** | Autonomous AI Agent Cluster |
| **Purpose** | Self-orchestrating software engineering team powered by multi-agent AI |
| **Core Innovation** | OWP (OpenClaw Wire Protocol) — 75% token reduction in inter-agent communication |
| **Infrastructure** | Google Kubernetes Engine (GKE) with Terraform IaC |
| **Agent Count** | 13 specialized AI engineers (Python, TypeScript, Go) |
| **Access Level** | Root-level cluster access for all agents |

### What is LittleShrimp Farm?

LittleShrimp Farm transforms the traditional software development lifecycle by replacing human-dependent workflows with an autonomous cluster of AI agents. Each agent specializes in a specific engineering discipline—from architecture and backend development to security auditing and DevOps—working in concert through a deterministic orchestration layer.

The system accepts high-level task descriptions (e.g., *"Build a user authentication system with JWT and refresh tokens"*) and autonomously:
1. **Plans** the implementation strategy
2. **Assigns** subtasks to specialized agents
3. **Executes** code, tests, and deployments directly on Kubernetes
4. **Reviews** output for quality and security compliance
5. **Delivers** production-ready artifacts

## Corporate Vision & Engineering Doctrine

At LittleShrimp Farm, we believe that the future of software development demands a paradigm shift from human-dependent workflows to autonomous, self-orchestrating engineering clusters. Our doctrine is rooted in three foundational pillars:

### 1. Zero-Frictional Abstraction
We eliminate the latency between orchestration and execution by granting agents direct root access to cluster resources. Through our **OWP protocol**, inter-agent communication is compressed into a minimal wire format, stripping away redundant token overhead while preserving full semantic fidelity.

### 2. Autonomous Decentralization
Legacy CI/CD pipelines rely on fragile, centralized controllers. LittleShrimp pioneers distributed architectures where each of the 13 agents possesses high operational autonomy. In the event of network segmentation or orchestrator failure, edge agents maintain localized determinism, ensuring zero disruption to foundational workloads.

### 3. Absolute Observability
Infrastructure is only as reliable as its telemetry. We engineer out-of-band monitoring channels that provide real-time visibility into every computing layer—from high-level task assignments down to underlying `kubectl` executions, container lifecycle events, and cluster resource utilization—without imposing overhead on agent workloads.

## Core Competencies

Our engineering initiatives span across several deep-tech disciplines:

* **Distributed Orchestration:** A TypeScript-based master orchestrator capable of synchronizing state across 13 geographically dispersed AI agents, each with specialized competencies.
* **Hardware-Level Integration:** Direct, programmatic interoperability with Kubernetes (GKE), enabling agents to execute `kubectl`, `apt`, `pip`, `docker`, and arbitrary shell commands with root privileges.
* **High-Performance Telemetry:** Real-time WebSocket-powered dashboards displaying agent health, task progression, and cluster metrics at sub-second refresh rates.
* **Automated Provisioning:** Terraform-driven infrastructure-as-code (IaC) engines that transform complex GKE topologies into verifiable, repeatable operations.
* **Secure Communications:** Implementation of zero-trust frameworks with secret management via Kubernetes Secrets, isolating API keys and sensitive credentials from agent workloads.

## Agent Roster (13 Specialized Engineers)

| Code | Name | Stack | Responsibility |
|------|------|-------|----------------|
| **ORC** | Orchestrator | TypeScript | Task planning, assignment, progress tracking |
| **ARC** | Architect | Python | System design, ERD, API contracts, architecture review |
| **DBA** | Database | TypeScript | Schema design, migrations, indexing, query optimization |
| **BKD** | Backend | Python | FastAPI services, business logic, REST/GraphQL APIs |
| **FRD** | Frontend | Python | React components, hooks, accessibility, state management |
| **SEC** | Security | Go | OWASP audit, secret scanning, CVE analysis, compliance |
| **QAT** | QA | TypeScript | Unit tests, E2E tests, load testing, coverage analysis |
| **OPS** | DevOps | Go | K8s deployments, CI/CD pipelines, monitoring, alerting |
| **AIM** | AI/ML | Python | LLM integrations, embeddings, RAG pipelines, fine-tuning |
| **CRV** | Code Review | Python | PR reviews, quality gates, style enforcement, refactoring |
| **DOC** | Docs Writer | Python | API documentation, CHANGELOG, README, technical writing |
| **PRF** | Performance | Python | Profiling, bottleneck analysis, optimization recommendations |
| **UXA** | UX | Python | WCAG audits, accessibility testing, UX research |

## OWP Protocol (75% Token Savings)

Agents communicate using a compressed wire format instead of natural language JSON:

```
# Traditional JSON (84 tokens)
{"type":"task.assigned","from_agent":"orchestrator","to_agent":"backend-agent",
 "task_id":"t7x9","priority":2,"dependencies":["architect","database"],...}

# OWP Format (22 tokens)
OWP1|ORC|BKD|t7x9|TA|2|ctx:t7x9|st:st_03;d:Implement JWT auth API;dep:[ARC,DBA]|dccea22f
```

**Protocol Breakdown:**
- `OWP1` — Protocol version
- `ORC|BKD` — From Orchestrator to Backend
- `t7x9` — Task ID
- `TA` — Task Assigned message type
- `2` — Priority level
- `ctx:t7x9` — Context reference
- `st:st_03` — State machine position
- `d:...` — Task description
- `dep:[ARC,DBA]` — Dependency list
- `dccea22f` — Checksum

## Root Access & Shell Execution

Every agent has direct shell access to the cluster:

```python
# In agent code
await self.shell.kubectl("get pods -n openclaw")
await self.shell.apt_install("git curl wget")
await self.shell.pip_install("semgrep bandit")
await self.shell.run("docker build -t myimage .")
await self.shell.write_and_apply(k8s_manifest_yaml)
```

## Project Structure

```
LittleShrimp-Farm/
├── agents/              # Python + Go agent implementations
│   ├── base_agent.py    # Base class (original)
│   ├── backend_agent.py # Backend agent example
│   └── security_agent.go # Security agent (Go)
├── prompts/             # System prompts for all 13 agents
│   ├── __init__.py      # Registry + get_prompt() helper
│   ├── 01_orchestrator.py
│   ├── 02_architect.py
│   ├── 03_database.py
│   ├── 04_backend.py
│   ├── 05_frontend.py
│   ├── 06_security.py
│   ├── 07_qa_devops_aiml.py
│   └── 08_review_docs_perf_ux.py
├── protocol/            # OWP + Shell executor
│   ├── owp.py           # OpenClaw Wire Protocol (75% token savings)
│   ├── owp_prompt_addon.py # Addon for injecting into system prompt
│   ├── shell_executor.py   # Root shell access (kubectl, apt, pip, ...)
│   └── root_agent.py    # New base class (OWP + shell unified)
├── orchestrator/
│   └── index.ts         # Master Orchestrator (TypeScript)
├── dashboard/
│   └── index.html       # Real-time cluster dashboard
├── docker/
│   ├── Dockerfile.python       # Python agents
│   ├── Dockerfile.orchestrator # TypeScript orchestrator + TS agents
│   ├── Dockerfile.go           # Go agents (security, devops)
│   └── Dockerfile.dashboard    # Dashboard (nginx + node API)
├── k8s/
│   └── manifests.yaml   # K8s deployments for all agents + Redis + NodePort
├── terraform/
│   └── main.tf          # GCP infrastructure (GKE, Pub/Sub, Registry, IP)
├── scripts/
│   └── deploy.sh        # One-shot deploy script
├── cloudbuild.yaml      # CI/CD pipeline
├── requirements.txt     # Python dependencies
├── package.json         # Node.js dependencies
└── tsconfig.json        # TypeScript config
```

## Quick Deploy (One-Shot)

```bash
# Prerequisites: gcloud, terraform, kubectl, docker
bash scripts/deploy.sh YOUR_PROJECT_ID YOUR_ANTHROPIC_KEY

# Access dashboard at
http://<STATIC_IP>:30080
```

## Step-by-Step Deployment

```bash
# 1. Authenticate with GCP
gcloud auth login
gcloud auth application-default login
gcloud config set project YOUR_PROJECT_ID

# 2. Provision infrastructure
cd terraform/
terraform init
terraform apply -var="project_id=YOUR_PROJECT_ID"
# Copy STATIC_IP and REGISTRY from output

# 3. Connect to cluster
gcloud container clusters get-credentials openclaw-cluster \
  --zone asia-southeast1-a --project YOUR_PROJECT_ID

# 4. Create secrets
kubectl create namespace openclaw
kubectl create secret generic openclaw-secrets \
  --from-literal=anthropic-api-key=YOUR_KEY \
  --namespace openclaw

# 5. Build & push images
REGISTRY="asia-southeast1-docker.pkg.dev/YOUR_PROJECT_ID/openclaw"
gcloud auth configure-docker asia-southeast1-docker.pkg.dev

docker build -f docker/Dockerfile.python       -t $REGISTRY/python-agent:latest .
docker build -f docker/Dockerfile.orchestrator -t $REGISTRY/orchestrator:latest .
docker build -f docker/Dockerfile.go           -t $REGISTRY/go-agent:latest .
docker build -f docker/Dockerfile.dashboard    -t $REGISTRY/dashboard:latest .

docker push $REGISTRY/python-agent:latest
docker push $REGISTRY/orchestrator:latest
docker push $REGISTRY/go-agent:latest
docker push $REGISTRY/dashboard:latest

# 6. Deploy to Kubernetes
sed -e "s|REGISTRY|$REGISTRY|g" -e "s|PROJECT_ID|YOUR_PROJECT_ID|g" \
  k8s/manifests.yaml | kubectl apply -f -

# 7. Verify deployment
kubectl get pods -n openclaw
```

## Submit Tasks

```bash
# Via Dashboard
open http://<STATIC_IP>:30080

# Via API
curl -X POST http://<STATIC_IP>:30080/api/tasks \
  -H 'Content-Type: application/json' \
  -d '{"description": "Build user authentication with JWT and refresh tokens"}'

# Check status
curl http://<STATIC_IP>:30080/api/tasks
```

## Cost Estimation

| Mode | Node Type | Monthly Cost |
|------|-----------|--------------|
| Dev/Test | e2-standard-2 Spot | ~$22 |
| **Recommended** | e2-standard-2 On-Demand | **~$53** |
| Production | e2-standard-4 On-Demand | ~$110 |

To change mode: Edit `terraform/main.tf` → `use_spot = true` then `terraform apply`

## Common Commands

```bash
# List pods
kubectl get pods -n openclaw -o wide

# View agent logs
kubectl logs -n openclaw deploy/orchestrator -f
kubectl logs -n openclaw deploy/backend-agent -f

# Restart an agent
kubectl rollout restart deployment/backend-agent -n openclaw

# Monitor resource usage
kubectl top pods -n openclaw

# Pause cluster (no VM charges)
gcloud container clusters resize openclaw-cluster \
  --node-pool main-pool --num-nodes 0 --zone asia-southeast1-a

# Resume cluster
gcloud container clusters resize openclaw-cluster \
  --node-pool main-pool --num-nodes 1 --zone asia-southeast1-a
```

## Open Source Philosophy

LittleShrimp Farm was founded on the principles of open collaboration and peer-reviewed software engineering. While our proprietary integrations serve enterprise workloads, we remain deeply committed to contributing core technological advancements back to the broader developer ecosystem. We actively maintain and sponsor projects targeting:

- **Go-based consensus algorithms** and networking primitives for agent coordination.
- **React/Next.js architectures** optimized for high-refresh-rate data visualization.
- **Embedded Linux and Buildroot configurations** for edge computing scenarios.
- **Kubernetes operators** for autonomous workload management.

---

<div align="center">
  <i>For investment inquiries, enterprise engagement, or architectural consulting, please reach out through our official channels.</i>
</div>
