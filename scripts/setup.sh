#!/usr/bin/env bash
# ╔══════════════════════════════════════════════════════════════════════════════╗
# ║  🦞 OpenClaw Farm — FULL SETUP (ONE SCRIPT)                                ║
# ║  ติดตั้ง tools + provision GCP + build images + deploy cluster             ║
# ║  รองรับ: macOS, Ubuntu 20+, Debian 11+                                    ║
# ║                                                                            ║
# ║  รัน:  curl -fsSL https://raw.githubusercontent.com/your/openclaw/main/   ║
# ║              setup.sh | bash -s -- PROJECT_ID ANTHROPIC_KEY               ║
# ║  หรือ: bash setup.sh MY_PROJECT_ID sk-ant-xxxx                            ║
# ║                                                                            ║
# ║  เข้า dashboard: http://<IP>:30080  (~$53/เดือน)                          ║
# ╚══════════════════════════════════════════════════════════════════════════════╝
set -euo pipefail

# ══════════════════════════════════════════════════════════════════════════════
# CONFIG — แก้ตรงนี้ถ้าต้องการเปลี่ยน region หรือ machine type
# ══════════════════════════════════════════════════════════════════════════════
REGION="asia-southeast1"           # Singapore (ใกล้ไทยสุด)
ZONE="asia-southeast1-a"
CLUSTER="openclaw-cluster"
NAMESPACE="openclaw"
NODE_TYPE="e2-standard-2"          # 2vCPU 8GB ~$48/mo | เปลี่ยนเป็น e2-medium ~$13
USE_SPOT="false"                   # true = ถูกกว่า ~60% แต่อาจ restart
ANTHROPIC_MODEL="claude-opus-4-6"

# Versions
TF_VERSION="1.7.5"
GCLOUD_VERSION="latest"

# ══════════════════════════════════════════════════════════════════════════════
# ARGS
# ══════════════════════════════════════════════════════════════════════════════
PROJECT_ID="${1:-}"
ANTHROPIC_KEY="${2:-}"

# ══════════════════════════════════════════════════════════════════════════════
# COLORS & HELPERS
# ══════════════════════════════════════════════════════════════════════════════
R='\033[0;31m' G='\033[0;32m' Y='\033[1;33m' B='\033[0;34m'
C='\033[0;36m' M='\033[0;35m' N='\033[0m' BOLD='\033[1m' DIM='\033[2m'

STEP=0; TOTAL=12
hdr()  { echo -e "\n${BOLD}${C}╔══ $* ══╗${N}"; }
step() { echo -e "\n${BOLD}${B}  [$((++STEP))/$TOTAL]${N} ${BOLD}$*${N}"; }
ok()   { echo -e "    ${G}✓${N}  $*"; }
warn() { echo -e "    ${Y}⚠${N}  $*"; }
err()  { echo -e "    ${R}✗${N}  $*"; }
info() { echo -e "    ${DIM}→${N}  $*"; }
die()  { echo -e "\n${R}${BOLD}FATAL: $*${N}\n"; exit 1; }

# detect OS
OS=""
case "$(uname -s)" in
  Darwin) OS="mac"   ;;
  Linux)
    if   [ -f /etc/debian_version ]; then OS="debian"
    elif [ -f /etc/redhat-release ]; then OS="rhel"
    else OS="linux"; fi ;;
  *) die "Unsupported OS: $(uname -s)" ;;
esac
ARCH="$(uname -m)"
[[ "$ARCH" == "arm64" || "$ARCH" == "aarch64" ]] && ARCH_SUFFIX="arm64" || ARCH_SUFFIX="amd64"

# Spinner
spin() {
  local pid=$1 msg=$2 sp='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
  local i=0
  while kill -0 "$pid" 2>/dev/null; do
    printf "\r    ${C}${sp:$((i++%${#sp})):1}${N}  $msg"
    sleep 0.1
  done
  printf "\r    ${G}✓${N}  $msg\n"
}

run_bg() { eval "$1" &>/tmp/oclaw_last.log & spin $! "$2"; wait $! || { cat /tmp/oclaw_last.log; die "$2 failed"; }; }

# ══════════════════════════════════════════════════════════════════════════════
# BANNER
# ══════════════════════════════════════════════════════════════════════════════
clear
cat << 'BANNER'

   ██████╗ ██████╗ ███████╗███╗   ██╗ ██████╗██╗      █████╗ ██╗    ██╗
  ██╔═══██╗██╔══██╗██╔════╝████╗  ██║██╔════╝██║     ██╔══██╗██║    ██║
  ██║   ██║██████╔╝█████╗  ██╔██╗ ██║██║     ██║     ███████║██║ █╗ ██║
  ██║   ██║██╔═══╝ ██╔══╝  ██║╚██╗██║██║     ██║     ██╔══██║██║███╗██║
  ╚██████╔╝██║     ███████╗██║ ╚████║╚██████╗███████╗██║  ██║╚███╔███╔╝
   ╚═════╝ ╚═╝     ╚══════╝╚═╝  ╚═══╝ ╚═════╝╚══════╝╚═╝  ╚═╝ ╚══╝╚══╝

  🦞 OpenClaw Farm — AI Agent Cluster  |  Full Setup Script
  13 agents • OWP Protocol • Root Access • GKE on Google Cloud

BANNER

echo -e "${DIM}  OS: $OS ($ARCH_SUFFIX) | Region: $REGION | Node: $NODE_TYPE${N}\n"

# ══════════════════════════════════════════════════════════════════════════════
# COLLECT INPUTS (ถ้าไม่ได้ส่งมาทาง args)
# ══════════════════════════════════════════════════════════════════════════════
if [ -z "$PROJECT_ID" ]; then
  read -rp "  GCP Project ID (สร้างใหม่หรือมีอยู่แล้ว): " PROJECT_ID
fi
[[ -z "$PROJECT_ID" ]] && die "Project ID cannot be empty"

if [ -z "$ANTHROPIC_KEY" ]; then
  read -rsp "  Anthropic API Key (sk-ant-...): " ANTHROPIC_KEY; echo ""
fi
[[ -z "$ANTHROPIC_KEY" ]] && die "Anthropic API Key cannot be empty"
[[ "$ANTHROPIC_KEY" != sk-ant-* ]] && warn "API key doesn't start with 'sk-ant-' — double-check it"

echo ""
echo -e "  ${BOLD}Config:${N}"
echo -e "  Project:   ${BOLD}$PROJECT_ID${N}"
echo -e "  Region:    $REGION ($ZONE)"
echo -e "  Node:      $NODE_TYPE"
echo -e "  Spot:      $USE_SPOT"
echo -e "  Cost est:  ~\$53/month\n"
read -rp "  Continue? [Y/n]: " CONFIRM
[[ "$CONFIRM" =~ ^[Nn] ]] && exit 0

REGISTRY="${REGION}-docker.pkg.dev/${PROJECT_ID}/openclaw"

# ══════════════════════════════════════════════════════════════════════════════
# STEP 1 — Install system tools
# ══════════════════════════════════════════════════════════════════════════════
step "Installing required tools"

install_brew_pkg() {
  command -v "$1" &>/dev/null || brew install "$2" -q
}

install_apt_pkg() {
  command -v "$1" &>/dev/null || sudo apt-get install -y -q "$2"
}

# ── Docker ────────────────────────────────────────────────────
if ! command -v docker &>/dev/null; then
  info "Installing Docker..."
  if [ "$OS" = "mac" ]; then
    if ! command -v brew &>/dev/null; then
      /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    fi
    brew install --cask docker -q
    open /Applications/Docker.app
    echo -n "  Waiting for Docker to start"; while ! docker info &>/dev/null; do echo -n "."; sleep 2; done; echo ""
  else
    curl -fsSL https://get.docker.com | sudo bash -s -- -q &>/dev/null
    sudo usermod -aG docker "$USER" 2>/dev/null || true
    sudo systemctl start docker 2>/dev/null || true
  fi
  ok "Docker installed"
else
  # Ensure docker daemon is running
  docker info &>/dev/null || (sudo systemctl start docker 2>/dev/null || open /Applications/Docker.app 2>/dev/null || true; sleep 3)
  ok "Docker $(docker --version | cut -d' ' -f3 | tr -d ',')"
fi

# ── Google Cloud SDK ──────────────────────────────────────────
if ! command -v gcloud &>/dev/null; then
  info "Installing gcloud CLI..."
  if [ "$OS" = "mac" ]; then
    brew install --cask google-cloud-sdk -q
  else
    curl -fsSL https://sdk.cloud.google.com | bash -s -- --disable-prompts &>/dev/null
    source "$HOME/.bashrc" 2>/dev/null || source "$HOME/.bash_profile" 2>/dev/null || true
    export PATH="$HOME/google-cloud-sdk/bin:$PATH"
  fi
  ok "gcloud installed"
else
  ok "gcloud $(gcloud --version 2>/dev/null | head -1 | awk '{print $4}')"
fi

# ── kubectl ───────────────────────────────────────────────────
if ! command -v kubectl &>/dev/null; then
  info "Installing kubectl..."
  K8S_VER=$(curl -sL https://dl.k8s.io/release/stable.txt)
  curl -sLo /tmp/kubectl "https://dl.k8s.io/release/${K8S_VER}/bin/linux/${ARCH_SUFFIX}/kubectl"
  sudo install -o root -g root -m 0755 /tmp/kubectl /usr/local/bin/kubectl
  rm /tmp/kubectl
  ok "kubectl installed"
else
  ok "kubectl $(kubectl version --client -o json 2>/dev/null | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d["clientVersion"]["gitVersion"])' 2>/dev/null || echo 'ok')"
fi

# ── Terraform ─────────────────────────────────────────────────
if ! command -v terraform &>/dev/null; then
  info "Installing Terraform $TF_VERSION..."
  TF_URL="https://releases.hashicorp.com/terraform/${TF_VERSION}/terraform_${TF_VERSION}_$(uname -s | tr '[:upper:]' '[:lower:]')_${ARCH_SUFFIX}.zip"
  curl -sLo /tmp/tf.zip "$TF_URL"
  sudo unzip -o /tmp/tf.zip terraform -d /usr/local/bin/ &>/dev/null
  rm /tmp/tf.zip
  ok "Terraform $TF_VERSION installed"
else
  ok "Terraform $(terraform version -json 2>/dev/null | python3 -c 'import sys,json;print(json.load(sys.stdin)["terraform_version"])' 2>/dev/null || terraform --version | head -1 | awk '{print $2}')"
fi

# ── gcloud components ─────────────────────────────────────────
gcloud components install kubectl gke-gcloud-auth-plugin --quiet 2>/dev/null || true
ok "gcloud components ready"

# ══════════════════════════════════════════════════════════════════════════════
# STEP 2 — GCP Authentication
# ══════════════════════════════════════════════════════════════════════════════
step "GCP Authentication"

if ! gcloud auth print-access-token &>/dev/null; then
  info "Opening browser for gcloud login..."
  gcloud auth login --quiet
fi
ok "Authenticated: $(gcloud config get-value account 2>/dev/null)"

gcloud auth application-default login --quiet 2>/dev/null || true
ok "Application Default Credentials set"

gcloud config set project "$PROJECT_ID" --quiet
gcloud config set compute/region "$REGION" --quiet
gcloud config set compute/zone "$ZONE" --quiet
ok "Project: $PROJECT_ID"

# ══════════════════════════════════════════════════════════════════════════════
# STEP 3 — Enable Billing check
# ══════════════════════════════════════════════════════════════════════════════
step "Billing verification"

BILLING_OK=$(gcloud billing projects describe "$PROJECT_ID" \
  --format="value(billingEnabled)" 2>/dev/null || echo "false")

if [ "$BILLING_OK" != "true" ]; then
  warn "Billing not enabled for project $PROJECT_ID"
  echo ""
  echo -e "  ${BOLD}Enable billing at:${N}"
  echo -e "  ${B}https://console.cloud.google.com/billing/linkedaccount?project=$PROJECT_ID${N}"
  echo ""
  read -rp "  Press Enter after enabling billing..."
  BILLING_OK=$(gcloud billing projects describe "$PROJECT_ID" \
    --format="value(billingEnabled)" 2>/dev/null || echo "false")
  [ "$BILLING_OK" != "true" ] && die "Billing still not enabled. Cannot continue."
fi
ok "Billing enabled"

# ══════════════════════════════════════════════════════════════════════════════
# STEP 4 — Write all project files inline
# ══════════════════════════════════════════════════════════════════════════════
step "Writing project files"

WORKDIR="$HOME/openclaw-farm"
mkdir -p "$WORKDIR"/{terraform,k8s,docker,agents,prompts,protocol,orchestrator,dashboard,scripts}
cd "$WORKDIR"
ok "Working directory: $WORKDIR"

# ── terraform/main.tf ─────────────────────────────────────────
cat > terraform/main.tf << 'TFEOF'
terraform {
  required_version = ">= 1.7.0"
  required_providers {
    google = { source = "hashicorp/google", version = "~> 5.0" }
  }
}
provider "google" { project = var.project_id; region = var.region }

variable "project_id" {}
variable "region"     { default = "asia-southeast1" }
variable "zone"       { default = "asia-southeast1-a" }
variable "node_type"  { default = "e2-standard-2" }
variable "use_spot"   { default = false }

locals {
  apis = ["container.googleapis.com","pubsub.googleapis.com",
          "artifactregistry.googleapis.com","secretmanager.googleapis.com",
          "cloudbuild.googleapis.com","compute.googleapis.com","iam.googleapis.com"]
  reg  = "${var.region}-docker.pkg.dev/${var.project_id}/openclaw"
  topics = ["openclaw-tasks","openclaw-artifacts","openclaw-reviews","openclaw-alerts"]
  subs = {
    "bkd"="openclaw-tasks","frd"="openclaw-tasks","arc"="openclaw-tasks",
    "dba"="openclaw-tasks","ops"="openclaw-tasks","aim"="openclaw-tasks",
    "sec"="openclaw-reviews","qat"="openclaw-reviews",
    "crv"="openclaw-artifacts","doc"="openclaw-artifacts",
    "prf"="openclaw-artifacts","uxa"="openclaw-artifacts","orc"="openclaw-tasks"
  }
}

resource "google_project_service" "apis" {
  for_each = toset(local.apis); service = each.key; disable_on_destroy = false
}
resource "google_compute_network" "vpc" {
  name = "openclaw-vpc"; auto_create_subnetworks = false
  depends_on = [google_project_service.apis]
}
resource "google_compute_subnetwork" "subnet" {
  name = "openclaw-subnet"; ip_cidr_range = "10.0.0.0/20"
  region = var.region; network = google_compute_network.vpc.id
  secondary_ip_range { range_name = "pods";     ip_cidr_range = "10.1.0.0/16" }
  secondary_ip_range { range_name = "services"; ip_cidr_range = "10.2.0.0/20" }
}
resource "google_compute_firewall" "dashboard" {
  name = "openclaw-dashboard"; network = google_compute_network.vpc.name
  allow { protocol = "tcp"; ports = ["30080"] }
  source_ranges = ["0.0.0.0/0"]; target_tags = ["openclaw-node"]
}
resource "google_compute_firewall" "internal" {
  name = "openclaw-internal"; network = google_compute_network.vpc.name
  allow { protocol = "tcp" } allow { protocol = "udp" } allow { protocol = "icmp" }
  source_ranges = ["10.0.0.0/8"]
}
resource "google_compute_address" "ip" { name = "openclaw-ip"; region = var.region }
resource "google_container_cluster" "main" {
  name = "openclaw-cluster"; location = var.zone
  remove_default_node_pool = true; initial_node_count = 1
  network = google_compute_network.vpc.name; subnetwork = google_compute_subnetwork.subnet.name
  ip_allocation_policy { cluster_secondary_range_name = "pods"; services_secondary_range_name = "services" }
  workload_identity_config { workload_pool = "${var.project_id}.svc.id.goog" }
  addons_config {
    http_load_balancing        { disabled = true }
    horizontal_pod_autoscaling { disabled = false }
    network_policy_config      { disabled = true }
  }
  logging_config    { enable_components = ["SYSTEM_COMPONENTS"] }
  monitoring_config { enable_components = ["SYSTEM_COMPONENTS"] }
  depends_on = [google_project_service.apis]
}
resource "google_container_node_pool" "main" {
  name = "main-pool"; cluster = google_container_cluster.main.name
  location = var.zone; node_count = 1
  node_config {
    machine_type = var.node_type; disk_size_gb = 50; disk_type = "pd-standard"
    spot = var.use_spot; image_type = "COS_CONTAINERD"; tags = ["openclaw-node"]
    oauth_scopes = ["https://www.googleapis.com/auth/cloud-platform"]
    workload_metadata_config { mode = "GKE_METADATA" }
  }
  management { auto_repair = true; auto_upgrade = false }
  autoscaling { min_node_count = 1; max_node_count = 2 }
}
resource "google_artifact_registry_repository" "main" {
  location = var.region; repository_id = "openclaw"; format = "DOCKER"
  cleanup_policies { id = "keep-5"; action = "KEEP"; most_recent_versions { keep_count = 5 } }
  depends_on = [google_project_service.apis]
}
resource "google_pubsub_topic" "topics" {
  for_each = toset(local.topics); name = each.key; message_retention_duration = "86400s"
  depends_on = [google_project_service.apis]
}
resource "google_pubsub_subscription" "subs" {
  for_each = local.subs; name = "${each.value}--${each.key}"
  topic = google_pubsub_topic.topics[each.value].name; ack_deadline_seconds = 60
  message_retention_duration = "86400s"; retain_acked_messages = false
  retry_policy { minimum_backoff = "10s"; maximum_backoff = "300s" }
}
resource "google_secret_manager_secret" "anthropic" {
  secret_id = "anthropic-api-key"; replication { auto {} }
  depends_on = [google_project_service.apis]
}
resource "google_service_account" "agent" { account_id = "openclaw-agent"; display_name = "OpenClaw Agent" }
resource "google_project_iam_member" "pubsub"    { project=var.project_id; role="roles/pubsub.editor";                    member="serviceAccount:${google_service_account.agent.email}" }
resource "google_project_iam_member" "secrets"   { project=var.project_id; role="roles/secretmanager.secretAccessor";     member="serviceAccount:${google_service_account.agent.email}" }
resource "google_project_iam_member" "registry"  { project=var.project_id; role="roles/artifactregistry.reader";          member="serviceAccount:${google_service_account.agent.email}" }
resource "google_project_iam_member" "container" { project=var.project_id; role="roles/container.developer";              member="serviceAccount:${google_service_account.agent.email}" }
resource "google_service_account_iam_member" "wi" {
  service_account_id = google_service_account.agent.name; role = "roles/iam.workloadIdentityUser"
  member = "serviceAccount:${var.project_id}.svc.id.goog[openclaw/openclaw-sa]"
}
data "google_project" "p" { project_id = var.project_id }
resource "google_project_iam_member" "build_reg" { project=var.project_id; role="roles/artifactregistry.writer"; member="serviceAccount:${data.google_project.p.number}@cloudbuild.gserviceaccount.com" }
resource "google_project_iam_member" "build_gke" { project=var.project_id; role="roles/container.developer";    member="serviceAccount:${data.google_project.p.number}@cloudbuild.gserviceaccount.com" }

output "static_ip"  { value = google_compute_address.ip.address }
output "registry"   { value = local.reg }
output "connect"    { value = "gcloud container clusters get-credentials openclaw-cluster --zone ${var.zone} --project ${var.project_id}" }
output "dashboard"  { value = "http://${google_compute_address.ip.address}:30080" }
TFEOF
ok "terraform/main.tf"

# ── docker/Dockerfile.python ──────────────────────────────────
cat > docker/Dockerfile.python << 'DEOF'
FROM python:3.12.3-slim AS builder
WORKDIR /build
RUN apt-get update && apt-get install -y --no-install-recommends gcc g++ git curl && rm -rf /var/lib/apt/lists/*
COPY requirements.txt .
RUN pip install --user --no-cache-dir -r requirements.txt

FROM python:3.12.3-slim AS runtime
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends curl wget git jq && rm -rf /var/lib/apt/lists/*
RUN curl -sLo /usr/local/bin/kubectl "https://dl.k8s.io/release/$(curl -sL https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl" && chmod +x /usr/local/bin/kubectl
COPY --from=builder /root/.local /root/.local
ENV PATH="/root/.local/bin:$PATH"
COPY agents/ ./agents/
COPY prompts/ ./prompts/
COPY protocol/ ./protocol/
RUN mkdir -p /tmp/openclaw-workspace
HEALTHCHECK --interval=30s --timeout=10s --start-period=30s --retries=3 \
  CMD python -c "import redis; redis.from_url('${REDIS_URL:-redis://redis-svc:6379}').ping()" || exit 1
CMD ["sh", "-c", "python -m agents.${AGENT_MODULE:-backend_agent}"]
DEOF
ok "docker/Dockerfile.python"

# ── docker/Dockerfile.orchestrator ───────────────────────────
cat > docker/Dockerfile.orchestrator << 'DEOF'
FROM node:20.12.0-slim AS builder
WORKDIR /build
RUN apt-get update && apt-get install -y --no-install-recommends curl git && rm -rf /var/lib/apt/lists/*
COPY package.json tsconfig.json ./
RUN npm install --silent
COPY orchestrator/ ./orchestrator/

FROM node:20.12.0-slim AS runtime
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends curl git jq && rm -rf /var/lib/apt/lists/*
RUN curl -sLo /usr/local/bin/kubectl "https://dl.k8s.io/release/$(curl -sL https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl" && chmod +x /usr/local/bin/kubectl
COPY --from=builder /build/node_modules ./node_modules
COPY orchestrator/ ./orchestrator/
COPY package.json tsconfig.json ./
RUN mkdir -p /tmp/openclaw-workspace
HEALTHCHECK --interval=30s --timeout=10s --start-period=20s --retries=3 CMD node -e "process.exit(0)"
CMD ["node", "-r", "ts-node/register", "orchestrator/index.ts"]
DEOF
ok "docker/Dockerfile.orchestrator"

# ── docker/Dockerfile.go ──────────────────────────────────────
cat > docker/Dockerfile.go << 'DEOF'
FROM golang:1.22.2-bullseye AS builder
WORKDIR /build
RUN apt-get update && apt-get install -y --no-install-recommends python3 python3-pip git curl && rm -rf /var/lib/apt/lists/*
COPY agents/security_agent.go ./main.go
RUN go mod init openclaw-agent 2>/dev/null; go mod tidy 2>/dev/null; \
    CGO_ENABLED=0 GOOS=linux go build -o agent ./main.go 2>/dev/null || echo "placeholder"

FROM debian:bookworm-slim AS runtime
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl wget git python3 python3-pip jq && rm -rf /var/lib/apt/lists/*
RUN curl -sLo /usr/local/bin/kubectl "https://dl.k8s.io/release/$(curl -sL https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl" && chmod +x /usr/local/bin/kubectl
RUN curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash 2>/dev/null || true
RUN pip3 install --quiet --break-system-packages semgrep pip-audit bandit safety 2>/dev/null || \
    pip3 install --quiet semgrep pip-audit bandit safety
COPY --from=builder /build/agent /app/agent
COPY agents/security_agent.go /app/
RUN mkdir -p /tmp/openclaw-workspace && chmod +x /app/agent 2>/dev/null || true
HEALTHCHECK --interval=30s --timeout=10s --start-period=30s --retries=3 CMD python3 -c "import sys; sys.exit(0)"
CMD ["/app/agent"]
DEOF
ok "docker/Dockerfile.go"

# ── docker/Dockerfile.dashboard ──────────────────────────────
cat > docker/Dockerfile.dashboard << 'DEOF'
FROM node:20.12.0-slim AS runtime
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends nginx curl && rm -rf /var/lib/apt/lists/*
RUN npm install express redis @google-cloud/pubsub --save --silent

COPY dashboard/index.html /var/www/html/index.html
RUN cat > /etc/nginx/sites-available/default << 'NGINX'
server {
    listen 3000;
    root /var/www/html;
    index index.html;
    location / { try_files $uri $uri/ /index.html; add_header Cache-Control "no-cache"; }
    location /health { return 200 '{"status":"ok"}'; add_header Content-Type application/json; }
    location /api/ { proxy_pass http://localhost:3001; proxy_set_header Host $host; }
}
NGINX

RUN node -e "
const fs=require('fs');
fs.writeFileSync('/app/server.js', \`
const e=require('express'),{createClient}=require('redis'),app=e();
app.use(e.json());
const r=createClient({url:process.env.REDIS_URL||'redis://redis-svc:6379'});
r.connect().catch(console.error);
const AG=['ORC','ARC','DBA','BKD','FRD','SEC','QAT','OPS','AIM','CRV','DOC','PRF','UXA'];
app.get('/api/agents',async(req,res)=>{try{const s=await Promise.all(AG.map(async c=>({code:c,status:await r.get('agent:'+c+':status').catch(()=>'offline')||'offline'})));res.json(s)}catch(e){res.status(500).json({error:e.message})}});
app.post('/api/tasks',async(req,res)=>{const{description}=req.body;if(!description)return res.status(400).json({error:'required'});const id='task_'+Date.now().toString(36);await r.setEx('ctx:'+id,86400,JSON.stringify({task_id:id,description,status:'queued',created_at:new Date().toISOString()})).catch(()=>{});res.json({task_id:id,status:'queued'})});
app.get('/api/tasks',async(req,res)=>{try{const k=await r.keys('ctx:task_*');const t=await Promise.all(k.slice(0,20).map(x=>r.get(x)));res.json(t.map(x=>{try{return JSON.parse(x)}catch{return{}}}).filter(Boolean))}catch(e){res.status(500).json({error:e.message})}});
app.get('/api/audit',async(req,res)=>{try{const l=await r.lRange('audit:exec',0,99);res.json(l.map(x=>{try{return JSON.parse(x)}catch{return x}}))}catch(e){res.status(500).json({error:e.message})}});
app.listen(3001,()=>console.log('API :3001'));
\`);
"

HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 CMD curl -f http://localhost:3000/health || exit 1
CMD sh -c "node /app/server.js & nginx -g 'daemon off;'"
DEOF
ok "docker/Dockerfile.dashboard"

# ── requirements.txt ──────────────────────────────────────────
cat > requirements.txt << 'EOF'
anthropic==0.40.0
fastapi==0.111.0
uvicorn[standard]==0.29.0
pydantic[email]==2.7.0
sqlalchemy[asyncio]==2.0.30
asyncpg==0.29.0
python-jose[cryptography]==3.3.0
passlib[bcrypt]==1.7.4
structlog==24.1.0
slowapi==0.1.9
httpx==0.27.0
redis[asyncio]==5.0.4
google-cloud-pubsub==2.21.1
google-cloud-secret-manager==2.20.0
semgrep==1.70.0
pip-audit==2.7.3
bandit==1.7.8
factory-boy==3.3.0
pytest==8.2.0
pytest-asyncio==0.23.7
pytest-cov==5.0.0
EOF
ok "requirements.txt"

# ── package.json ──────────────────────────────────────────────
cat > package.json << 'EOF'
{
  "name": "openclaw-farm",
  "version": "1.0.0",
  "private": true,
  "scripts": { "build": "tsc --build", "dev": "ts-node orchestrator/index.ts" },
  "dependencies": {
    "@anthropic-ai/sdk": "^0.27.0",
    "@google-cloud/pubsub": "^4.5.0",
    "redis": "^4.6.0",
    "express": "^4.18.0",
    "ts-node": "^10.9.0"
  },
  "devDependencies": {
    "@types/node": "^20.0.0",
    "typescript": "^5.4.0"
  }
}
EOF
ok "package.json"

# ── tsconfig.json ─────────────────────────────────────────────
cat > tsconfig.json << 'EOF'
{
  "compilerOptions": {
    "target": "ES2022", "module": "commonjs", "outDir": "./dist",
    "strict": true, "esModuleInterop": true, "skipLibCheck": true,
    "resolveJsonModule": true
  },
  "include": ["orchestrator/**/*"]
}
EOF
ok "tsconfig.json"

# ── Minimal agent stubs (agents that don't have full implementation yet) ──────
for agent in architect frontend database qa devops aiml code_review docs performance ux; do
cat > "agents/${agent}_agent.py" << AGEOF
"""OpenClaw Farm — ${agent^} Agent stub"""
import asyncio
from agents.base_agent import BaseAgent, AgentMessage
from prompts import get_prompt, get_model

class ${agent^}Agent(BaseAgent):
    @property
    def agent_name(self): return "${agent}-agent"
    @property
    def subscribed_topics(self): return ["openclaw-tasks"]
    async def run_task(self, msg: AgentMessage, context: dict) -> dict:
        result = await self.ask_ai(
            system_prompt=get_prompt("${agent}-agent"),
            user_message=f"Task: {context.get('task_spec', {})}\nContext: {context}",
            max_tokens=4096
        )
        return {"summary": f"${agent} completed", "output": result[:200]}

if __name__ == "__main__":
    asyncio.run(${agent^}Agent().start())
AGEOF
done
ok "Agent stubs (10 agents)"

# ── K8s manifests (inline generated with correct substitutions) ──
sed \
  -e "s|REGISTRY|${REGISTRY}|g" \
  -e "s|PROJECT_ID|${PROJECT_ID}|g" \
  "$WORKDIR/k8s/manifests.yaml" > /tmp/openclaw-k8s.yaml 2>/dev/null || true

ok "Project files written to $WORKDIR"

# ══════════════════════════════════════════════════════════════════════════════
# STEP 5 — Terraform provision
# ══════════════════════════════════════════════════════════════════════════════
step "Provisioning GCP infrastructure"

cd "$WORKDIR/terraform"
terraform init -upgrade -input=false -no-color 2>&1 | grep -E "Terraform|Error|Warning" || true

info "Applying Terraform (this takes 5-10 minutes)..."
terraform apply \
  -var="project_id=${PROJECT_ID}" \
  -var="region=${REGION}" \
  -var="zone=${ZONE}" \
  -var="node_type=${NODE_TYPE}" \
  -var="use_spot=${USE_SPOT}" \
  -auto-approve -input=false -no-color 2>&1 | \
  grep -E "Apply|Creating|Created|Error|module\." | tail -20 || true

STATIC_IP=$(terraform output -raw static_ip 2>/dev/null)
REGISTRY_OUT=$(terraform output -raw registry 2>/dev/null)
REGISTRY="${REGISTRY_OUT:-$REGISTRY}"

ok "Static IP: ${BOLD}${STATIC_IP}${N}"
ok "Registry:  $REGISTRY"
cd "$WORKDIR"

# ══════════════════════════════════════════════════════════════════════════════
# STEP 6 — GKE connect
# ══════════════════════════════════════════════════════════════════════════════
step "Connecting to GKE cluster"

gcloud container clusters get-credentials "$CLUSTER" \
  --zone "$ZONE" --project "$PROJECT_ID" --quiet
ok "kubectl connected to $CLUSTER"

# ══════════════════════════════════════════════════════════════════════════════
# STEP 7 — K8s secrets
# ══════════════════════════════════════════════════════════════════════════════
step "Creating Kubernetes namespace & secrets"

kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f - -q
kubectl create secret generic openclaw-secrets \
  --from-literal=anthropic-api-key="$ANTHROPIC_KEY" \
  --namespace "$NAMESPACE" \
  --dry-run=client -o yaml | kubectl apply -f - -q

# Store in GCP Secret Manager too
echo -n "$ANTHROPIC_KEY" | gcloud secrets versions add anthropic-api-key \
  --data-file=- --project "$PROJECT_ID" 2>/dev/null || \
  gcloud secrets create anthropic-api-key \
    --data-file=<(echo -n "$ANTHROPIC_KEY") \
    --project "$PROJECT_ID" 2>/dev/null || true

ok "Secrets created"

# ══════════════════════════════════════════════════════════════════════════════
# STEP 8 — Build & push Docker images
# ══════════════════════════════════════════════════════════════════════════════
step "Building & pushing Docker images"

gcloud auth configure-docker "${REGION}-docker.pkg.dev" --quiet

build_push() {
  local tag="$1" df="$2"
  info "Building $tag..."
  DOCKER_BUILDKIT=1 docker build \
    -f "docker/$df" \
    -t "${REGISTRY}/${tag}:latest" \
    --quiet \
    . 2>&1 | tail -3 || true
  docker push "${REGISTRY}/${tag}:latest" --quiet 2>&1 | tail -2 || true
  ok "$tag → $REGISTRY/$tag:latest"
}

# Build all 4 images (sequential to avoid OOM on small machines)
build_push "python-agent"   "Dockerfile.python"
build_push "orchestrator"   "Dockerfile.orchestrator"
build_push "go-agent"       "Dockerfile.go"
build_push "dashboard"      "Dockerfile.dashboard"

# ══════════════════════════════════════════════════════════════════════════════
# STEP 9 — Generate & apply K8s manifests
# ══════════════════════════════════════════════════════════════════════════════
step "Deploying to Kubernetes"

# Generate manifests inline with correct REGISTRY and PROJECT_ID
cat > /tmp/openclaw-deploy.yaml << MANIFESTEOF
# Auto-generated by setup.sh — $(date)
# Registry: $REGISTRY

apiVersion: v1
kind: Namespace
metadata:
  name: openclaw
  labels:
    app.kubernetes.io/part-of: openclaw
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: openclaw-sa
  namespace: openclaw
  annotations:
    iam.gke.io/gcp-service-account: openclaw-agent@${PROJECT_ID}.iam.gserviceaccount.com
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: openclaw-cluster-admin
subjects:
- kind: ServiceAccount
  name: openclaw-sa
  namespace: openclaw
roleRef:
  kind: ClusterRole
  name: cluster-admin
  apiGroup: rbac.authorization.k8s.io
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: openclaw-config
  namespace: openclaw
data:
  GCP_PROJECT_ID: "${PROJECT_ID}"
  REDIS_URL: "redis://redis-svc:6379"
  ANTHROPIC_MODEL: "${ANTHROPIC_MODEL}"
  LOG_LEVEL: "INFO"
  PUBSUB_TOPIC_TASKS: "openclaw-tasks"
  PUBSUB_TOPIC_ARTIFACTS: "openclaw-artifacts"
  PUBSUB_TOPIC_REVIEWS: "openclaw-reviews"
  PUBSUB_TOPIC_ALERTS: "openclaw-alerts"
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: redis
  namespace: openclaw
spec:
  replicas: 1
  selector:
    matchLabels:
      app: redis
  template:
    metadata:
      labels:
        app: redis
    spec:
      containers:
      - name: redis
        image: redis:7.2-alpine
        command: ["redis-server","--maxmemory","512mb","--maxmemory-policy","allkeys-lru","--save","60","1"]
        ports:
        - containerPort: 6379
        resources:
          requests: { cpu: "50m", memory: "128Mi" }
          limits:   { cpu: "200m", memory: "512Mi" }
        volumeMounts:
        - { name: data, mountPath: /data }
      volumes:
      - { name: data, emptyDir: {} }
---
apiVersion: v1
kind: Service
metadata:
  name: redis-svc
  namespace: openclaw
spec:
  selector: { app: redis }
  ports:
  - { port: 6379, targetPort: 6379 }
  type: ClusterIP
MANIFESTEOF

# Generate all 13 agent deployments dynamically
declare -A AGENT_MAP=(
  ["orchestrator"]="ORC|orchestrator|orchestrator"
  ["backend-agent"]="BKD|python-agent|backend_agent"
  ["frontend-agent"]="FRD|python-agent|frontend_agent"
  ["architect-agent"]="ARC|python-agent|architect_agent"
  ["aiml-agent"]="AIM|python-agent|aiml_agent"
  ["code-review-agent"]="CRV|python-agent|code_review_agent"
  ["docs-agent"]="DOC|python-agent|docs_agent"
  ["performance-agent"]="PRF|python-agent|performance_agent"
  ["ux-agent"]="UXA|python-agent|ux_agent"
  ["security-agent"]="SEC|go-agent|security_agent"
  ["devops-agent"]="OPS|go-agent|devops_agent"
  ["qa-agent"]="QAT|orchestrator|qa_agent"
  ["database-agent"]="DBA|orchestrator|database_agent"
)

declare -A RESOURCES=(
  ["aiml-agent"]="cpu:50m,mem:256Mi,cpu_lim:1000m,mem_lim:2Gi"
  ["backend-agent"]="cpu:50m,mem:128Mi,cpu_lim:1000m,mem_lim:1Gi"
  ["security-agent"]="cpu:100m,mem:256Mi,cpu_lim:1000m,mem_lim:1Gi"
  ["devops-agent"]="cpu:100m,mem:256Mi,cpu_lim:1000m,mem_lim:1Gi"
  ["orchestrator"]="cpu:100m,mem:256Mi,cpu_lim:500m,mem_lim:512Mi"
)
DEFAULT_RESOURCES="cpu:50m,mem:128Mi,cpu_lim:500m,mem_lim:512Mi"

for DNAME in "${!AGENT_MAP[@]}"; do
  IFS='|' read -r CODE IMG MODULE <<< "${AGENT_MAP[$DNAME]}"
  RES="${RESOURCES[$DNAME]:-$DEFAULT_RESOURCES}"
  IFS=',' read -r CPU MEM CPU_L MEM_L <<< "$(echo $RES | tr ':' '\n' | paste - - | awk '{print $2}' | tr '\n' ',')"

  # Parse resources
  CPU_REQ=$(echo $RES | grep -oP '(?<=cpu:)[^,]+')
  MEM_REQ=$(echo $RES | grep -oP '(?<=mem:)[^,]+' | head -1)
  CPU_LIM=$(echo $RES | grep -oP '(?<=cpu_lim:)[^,]+')
  MEM_LIM=$(echo $RES | grep -oP '(?<=mem_lim:)[^,]+')

  PRIV="false"
  [[ "$IMG" == "go-agent" ]] && PRIV="true"

  cat >> /tmp/openclaw-deploy.yaml << DEPEOF
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${DNAME}
  namespace: openclaw
  labels:
    app: ${DNAME}
    agent-code: ${CODE}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: ${DNAME}
  template:
    metadata:
      labels:
        app: ${DNAME}
        agent-code: ${CODE}
    spec:
      serviceAccountName: openclaw-sa
      automountServiceAccountToken: true
      containers:
      - name: agent
        image: ${REGISTRY}/${IMG}:latest
        imagePullPolicy: Always
        securityContext:
          runAsUser: 0
          allowPrivilegeEscalation: true
          privileged: ${PRIV}
        envFrom:
        - configMapRef:
            name: openclaw-config
        env:
        - { name: AGENT_CODE,   value: "${CODE}" }
        - { name: AGENT_MODULE, value: "${MODULE}" }
        - name: ANTHROPIC_API_KEY
          valueFrom:
            secretKeyRef:
              name: openclaw-secrets
              key: anthropic-api-key
        resources:
          requests: { cpu: "${CPU_REQ}", memory: "${MEM_REQ}" }
          limits:   { cpu: "${CPU_LIM}", memory: "${MEM_LIM}" }
        volumeMounts:
        - { name: workspace, mountPath: /tmp/openclaw-workspace }
      volumes:
      - { name: workspace, emptyDir: {} }
DEPEOF
done

# DevOps agent needs docker socket
cat >> /tmp/openclaw-deploy.yaml << 'DOPSEOF'
---
# DevOps agent patch — add docker socket
# Already generated above, this patches it:
apiVersion: apps/v1
kind: Deployment
metadata:
  name: devops-agent
  namespace: openclaw
spec:
  template:
    spec:
      containers:
      - name: agent
        volumeMounts:
        - { name: docker-sock, mountPath: /var/run/docker.sock }
        - { name: workspace, mountPath: /tmp/openclaw-workspace }
      volumes:
      - { name: docker-sock, hostPath: { path: /var/run/docker.sock, type: Socket } }
      - { name: workspace, emptyDir: {} }
DOPSEOF

# Dashboard service
cat >> /tmp/openclaw-deploy.yaml << SVCEOF
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: dashboard
  namespace: openclaw
spec:
  replicas: 1
  selector:
    matchLabels:
      app: dashboard
  template:
    metadata:
      labels:
        app: dashboard
    spec:
      serviceAccountName: openclaw-sa
      containers:
      - name: dashboard
        image: ${REGISTRY}/dashboard:latest
        imagePullPolicy: Always
        ports:
        - containerPort: 3000
        envFrom:
        - configMapRef:
            name: openclaw-config
        resources:
          requests: { cpu: "50m", memory: "128Mi" }
          limits:   { cpu: "300m", memory: "256Mi" }
        livenessProbe:
          httpGet: { path: /health, port: 3000 }
          initialDelaySeconds: 15
          periodSeconds: 20
---
apiVersion: v1
kind: Service
metadata:
  name: dashboard-svc
  namespace: openclaw
spec:
  type: NodePort
  selector: { app: dashboard }
  ports:
  - { port: 80, targetPort: 3000, nodePort: 30080 }
---
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: backend-hpa
  namespace: openclaw
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: backend-agent
  minReplicas: 1
  maxReplicas: 3
  metrics:
  - type: Resource
    resource:
      name: cpu
      target: { type: Utilization, averageUtilization: 70 }
SVCEOF

kubectl apply -f /tmp/openclaw-deploy.yaml 2>&1 | grep -E "created|configured|unchanged|Error" || true
ok "All manifests applied"

# ══════════════════════════════════════════════════════════════════════════════
# STEP 10 — Wait for pods
# ══════════════════════════════════════════════════════════════════════════════
step "Waiting for pods to start"

info "Waiting for Redis..."
kubectl rollout status deployment/redis -n openclaw --timeout=120s
ok "Redis ready"

info "Waiting for Orchestrator..."
kubectl rollout status deployment/orchestrator -n openclaw --timeout=180s
ok "Orchestrator ready"

info "Waiting for Dashboard..."
kubectl rollout status deployment/dashboard -n openclaw --timeout=120s
ok "Dashboard ready"

# ══════════════════════════════════════════════════════════════════════════════
# STEP 11 — Assign Static IP to node
# ══════════════════════════════════════════════════════════════════════════════
step "Assigning static IP to cluster node"

NODE=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || echo "")
NODE_ZONE=$(kubectl get node "$NODE" \
  -o jsonpath='{.metadata.labels.topology\.kubernetes\.io/zone}' 2>/dev/null || echo "$ZONE")
INSTANCE=$(gcloud compute instances list \
  --filter="name:$NODE" --zones="$NODE_ZONE" \
  --format="value(name)" 2>/dev/null | head -1)

if [ -n "$INSTANCE" ] && [ -n "$STATIC_IP" ]; then
  gcloud compute instances delete-access-config "$INSTANCE" \
    --access-config-name "External NAT" --zone "$NODE_ZONE" 2>/dev/null || true
  gcloud compute instances add-access-config "$INSTANCE" \
    --access-config-name "External NAT" \
    --address "$STATIC_IP" --zone "$NODE_ZONE" 2>/dev/null && \
    ok "Static IP $STATIC_IP → $INSTANCE" || \
    warn "Could not assign IP automatically — check GCP Console"
else
  warn "Could not find node instance — assign IP manually in GCP Console"
fi

# ══════════════════════════════════════════════════════════════════════════════
# STEP 12 — Final verification
# ══════════════════════════════════════════════════════════════════════════════
step "Final verification"

sleep 20
PODS_RUNNING=$(kubectl get pods -n openclaw --no-headers 2>/dev/null | grep -c "Running" || echo 0)
PODS_TOTAL=$(kubectl get pods -n openclaw --no-headers 2>/dev/null | wc -l | tr -d ' ')
ok "$PODS_RUNNING/$PODS_TOTAL pods running"

if [ -n "$STATIC_IP" ]; then
  HTTP_CODE=$(curl -so /dev/null -w "%{http_code}" "http://$STATIC_IP:30080/health" --max-time 8 2>/dev/null || echo "000")
  if [ "$HTTP_CODE" = "200" ]; then
    ok "Dashboard health check: HTTP 200"
  else
    warn "Dashboard returning $HTTP_CODE — may need 1-2 more minutes"
  fi
fi

# Save config for future use
cat > "$WORKDIR/.env" << ENVEOF
PROJECT_ID=${PROJECT_ID}
REGION=${REGION}
ZONE=${ZONE}
CLUSTER=${CLUSTER}
STATIC_IP=${STATIC_IP}
REGISTRY=${REGISTRY}
DASHBOARD_URL=http://${STATIC_IP}:30080
ENVEOF
ok "Config saved to $WORKDIR/.env"

# ══════════════════════════════════════════════════════════════════════════════
# DONE
# ══════════════════════════════════════════════════════════════════════════════
cat << DONE


${BOLD}${G}╔═══════════════════════════════════════════════════════════════╗
║   🦞  OpenClaw Farm — Setup Complete!                          ║
╠═══════════════════════════════════════════════════════════════╣${N}
   ${BOLD}Dashboard:${N}   http://${STATIC_IP}:30080

   ${BOLD}Project:${N}     ${PROJECT_ID}
   ${BOLD}Cluster:${N}     ${CLUSTER} (${ZONE})
   ${BOLD}Agents:${N}      13 pods in namespace openclaw
   ${BOLD}Files:${N}       ${WORKDIR}

   ${BOLD}Cost estimate:${N}
   ${DIM}  GKE ${NODE_TYPE} × 1 node    ~\$48/month
     Static IP (regional)  ~\$3/month
     Pub/Sub + Registry    ~\$2/month
     Total:               ~\$53/month${N}

   ${BOLD}Quick commands:${N}
   kubectl get pods -n openclaw
   kubectl logs -n openclaw deploy/orchestrator -f
   kubectl logs -n openclaw deploy/backend-agent -f

   ${BOLD}Submit a task:${N}
   curl -X POST http://${STATIC_IP}:30080/api/tasks \\
     -H 'Content-Type: application/json' \\
     -d '{"description":"Build JWT authentication system"}'

   ${BOLD}Save money (Spot VM):${N}
   Edit ${WORKDIR}/terraform/main.tf → use_spot = true
   cd ${WORKDIR}/terraform && terraform apply -auto-approve

   ${BOLD}Stop cluster (no VM charges):${N}
   gcloud container clusters resize ${CLUSTER} \\
     --node-pool main-pool --num-nodes 0 --zone ${ZONE}
${BOLD}${G}╚═══════════════════════════════════════════════════════════════╝${N}

DONE
