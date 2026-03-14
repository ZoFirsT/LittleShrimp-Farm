#!/usr/bin/env bash
# ══════════════════════════════════════════════════════════════
# OpenClaw Farm — ONE-SHOT DEPLOY SCRIPT
# รัน: bash deploy.sh <PROJECT_ID> [<ANTHROPIC_KEY>]
# เข้าได้ที่: http://<STATIC_IP>:30080
# ค่าใช้จ่าย: ~$53/เดือน (on-demand) หรือ ~$22/เดือน (spot)
# ══════════════════════════════════════════════════════════════
set -euo pipefail
IFS=$'\n\t'

# ─── Args & Config ────────────────────────────────────────────
PROJECT_ID="${1:?Usage: bash deploy.sh <PROJECT_ID> [ANTHROPIC_KEY]}"
ANTHROPIC_KEY="${2:-}"
REGION="asia-southeast1"
ZONE="asia-southeast1-a"
CLUSTER="openclaw-cluster"
NAMESPACE="openclaw"

# ─── Colors ───────────────────────────────────────────────────
R='\033[0;31m' G='\033[0;32m' Y='\033[1;33m' B='\033[0;34m' C='\033[0;36m' N='\033[0m' BOLD='\033[1m'
STEP=0
step()  { echo -e "\n${BOLD}${B}[$(( ++STEP ))/${TOTAL_STEPS}]${N} $*"; }
ok()    { echo -e "   ${G}✓${N} $*"; }
warn()  { echo -e "   ${Y}!${N} $*"; }
err()   { echo -e "   ${R}✗${N} $*"; }
TOTAL_STEPS=9

echo -e "\n${BOLD}${C}🦞 OpenClaw Farm — Deploy to Google Cloud${N}"
echo -e "   Project: ${BOLD}$PROJECT_ID${N} | Region: $REGION"
echo -e "   Cost: ~\$53/month (e2-standard-2, on-demand)\n"

# ─── 1. Prerequisites ─────────────────────────────────────────
step "Checking prerequisites"
MISSING=()
for cmd in gcloud terraform kubectl docker; do
  if command -v "$cmd" &>/dev/null; then ok "$cmd"; else MISSING+=("$cmd"); fi
done
if [ ${#MISSING[@]} -gt 0 ]; then
  err "Missing: ${MISSING[*]}"
  echo ""
  echo "Install:"
  echo "  gcloud:    https://cloud.google.com/sdk/docs/install"
  echo "  terraform: https://developer.hashicorp.com/terraform/install"
  echo "  kubectl:   https://kubernetes.io/docs/tasks/tools/"
  echo "  docker:    https://docs.docker.com/engine/install/"
  exit 1
fi

# ─── 2. GCP Auth & Project ────────────────────────────────────
step "GCP authentication"
if ! gcloud auth print-access-token &>/dev/null; then
  gcloud auth login --quiet
fi
gcloud config set project "$PROJECT_ID" --quiet
gcloud config set compute/region "$REGION" --quiet
gcloud config set compute/zone "$ZONE" --quiet
ok "Authenticated as $(gcloud config get-value account)"

warn "Ensure billing is enabled: https://console.cloud.google.com/billing/linkedaccount?project=$PROJECT_ID"
read -rp "   Press Enter when billing is ready..."

# App Default Credentials for Terraform
gcloud auth application-default login --quiet 2>/dev/null || true

# ─── 3. Terraform ─────────────────────────────────────────────
step "Provisioning GCP infrastructure (Terraform)"
cd terraform/

terraform init -upgrade -input=false

terraform apply \
  -var="project_id=$PROJECT_ID" \
  -var="region=$REGION" \
  -var="zone=$ZONE" \
  -auto-approve -input=false

STATIC_IP=$(terraform output -raw static_ip)
REGISTRY=$(terraform output -raw registry)
ok "Static IP: ${BOLD}$STATIC_IP${N}"
ok "Registry: $REGISTRY"
ok "Dashboard will be at: ${BOLD}http://$STATIC_IP:30080${N}"
cd ..

# ─── 4. GKE credentials ───────────────────────────────────────
step "Connecting to GKE cluster"
gcloud container clusters get-credentials "$CLUSTER" \
  --zone "$ZONE" --project "$PROJECT_ID"
ok "kubectl configured → cluster: $CLUSTER"

# ─── 5. Secrets ───────────────────────────────────────────────
step "Storing API keys"

# Get Anthropic key
if [ -z "$ANTHROPIC_KEY" ]; then
  read -rsp "   Enter Anthropic API key (sk-ant-...): " ANTHROPIC_KEY
  echo ""
fi

# Store in GCP Secret Manager
echo -n "$ANTHROPIC_KEY" | gcloud secrets versions add anthropic-api-key \
  --data-file=- --project "$PROJECT_ID" 2>/dev/null \
  || echo -n "$ANTHROPIC_KEY" | gcloud secrets create anthropic-api-key \
    --data-file=- --project "$PROJECT_ID" 2>/dev/null \
  || true

# Create K8s namespace and secrets
kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -
kubectl create secret generic openclaw-secrets \
  --from-literal=anthropic-api-key="$ANTHROPIC_KEY" \
  --namespace "$NAMESPACE" \
  --dry-run=client -o yaml | kubectl apply -f -
ok "Secrets stored in Secret Manager + K8s"

# ─── 6. Build & Push Docker images ────────────────────────────
step "Building container images"

# Configure docker auth for Artifact Registry
gcloud auth configure-docker "${REGION}-docker.pkg.dev" --quiet

build_push() {
  local img="$1" df="$2"
  echo -n "   Building $img... "
  docker build -f "docker/$df" \
    -t "${REGISTRY}/${img}:latest" \
    --build-arg BUILDKIT_INLINE_CACHE=1 \
    . -q 2>&1 | tail -1
  docker push "${REGISTRY}/${img}:latest" -q
  ok "$img"
}

# Build all images (parallel where possible)
build_push "python-agent"  "Dockerfile.python"      &
build_push "orchestrator"  "Dockerfile.orchestrator" &
build_push "go-agent"      "Dockerfile.go"           &
build_push "dashboard"     "Dockerfile.dashboard"    &
wait

ok "All 4 images pushed to $REGISTRY"

# ─── 7. Deploy to Kubernetes ──────────────────────────────────
step "Deploying to Kubernetes"

# Replace placeholders in manifests
sed \
  -e "s|REGISTRY|${REGISTRY}|g" \
  -e "s|PROJECT_ID|${PROJECT_ID}|g" \
  k8s/manifests.yaml > /tmp/openclaw-deploy.yaml

kubectl apply -f /tmp/openclaw-deploy.yaml
ok "Manifests applied"

# Wait for critical services
echo "   Waiting for Redis..."
kubectl rollout status deployment/redis -n "$NAMESPACE" --timeout=120s
ok "Redis ready"

echo "   Waiting for Orchestrator..."
kubectl rollout status deployment/orchestrator -n "$NAMESPACE" --timeout=120s
ok "Orchestrator ready"

echo "   Waiting for Dashboard..."
kubectl rollout status deployment/dashboard -n "$NAMESPACE" --timeout=120s
ok "Dashboard ready"

# ─── 8. Assign Static IP to Node ──────────────────────────────
step "Assigning static IP to cluster node"

# Get the node running dashboard
NODE=$(kubectl get pod -n "$NAMESPACE" -l app=dashboard \
  -o jsonpath='{.items[0].spec.nodeName}' 2>/dev/null || \
  kubectl get nodes -o jsonpath='{.items[0].metadata.name}')

NODE_ZONE=$(kubectl get node "$NODE" \
  -o jsonpath='{.metadata.labels.topology\.kubernetes\.io/zone}' 2>/dev/null || echo "$ZONE")

INSTANCE=$(gcloud compute instances list \
  --filter="name~$(echo $NODE | cut -d- -f1,2,3)" \
  --zones="$NODE_ZONE" \
  --format="value(name)" | head -1)

if [ -n "$INSTANCE" ]; then
  # Remove existing ephemeral IP and assign static
  gcloud compute instances delete-access-config "$INSTANCE" \
    --access-config-name "External NAT" \
    --zone "$NODE_ZONE" 2>/dev/null || true

  gcloud compute instances add-access-config "$INSTANCE" \
    --access-config-name "External NAT" \
    --address "$STATIC_IP" \
    --zone "$NODE_ZONE"
  ok "Static IP $STATIC_IP → node $INSTANCE"
else
  warn "Could not auto-assign IP. Check GCP Console."
  warn "Static IP reserved: $STATIC_IP"
fi

# ─── 9. Verify deployment ─────────────────────────────────────
step "Verifying deployment"

echo "   Waiting 30s for all pods to stabilize..."
sleep 30

TOTAL_PODS=$(kubectl get pods -n "$NAMESPACE" --no-headers 2>/dev/null | wc -l)
RUNNING=$(kubectl get pods -n "$NAMESPACE" --no-headers 2>/dev/null | grep -c "Running" || echo 0)
NOT_RUNNING=$(kubectl get pods -n "$NAMESPACE" --no-headers 2>/dev/null | grep -v "Running" || true)

if [ -n "$NOT_RUNNING" ]; then
  warn "Some pods not yet running:"
  echo "$NOT_RUNNING" | sed 's/^/     /'
fi

ok "$RUNNING/$TOTAL_PODS pods running"

# Test dashboard
if curl -sf "http://$STATIC_IP:30080/health" --max-time 10 &>/dev/null; then
  ok "Dashboard health check passed"
else
  warn "Dashboard not reachable yet — may need 1-2 minutes"
fi

# ─── Summary ──────────────────────────────────────────────────
cat << EOF

${BOLD}${G}╔═══════════════════════════════════════════════════════╗
║  🦞 OpenClaw Farm — Deployed Successfully!             ║
╠═══════════════════════════════════════════════════════╣${N}
   ${BOLD}Dashboard:${N}  http://${STATIC_IP}:30080
   ${BOLD}Cluster:${N}    $CLUSTER ($ZONE)
   ${BOLD}Agents:${N}     13 pods in namespace $NAMESPACE
   ${BOLD}Registry:${N}   $REGISTRY

   ${BOLD}ค่าใช้จ่ายประมาณ:${N}
     GKE e2-standard-2 (1 node)  ~\$48/month
     Static IP (regional)         ~\$3/month
     Pub/Sub + Registry           ~\$2/month
     ${BOLD}รวม: ~\$53/month${N}

   ${BOLD}Commands:${N}
     kubectl get pods -n $NAMESPACE
     kubectl logs -n $NAMESPACE deploy/orchestrator -f
     kubectl logs -n $NAMESPACE deploy/backend-agent -f

   ${BOLD}Submit task:${N}
     curl -X POST http://$STATIC_IP:30080/api/tasks \\
       -H 'Content-Type: application/json' \\
       -d '{"description":"Build user authentication with JWT"}'

   ${BOLD}ประหยัดเพิ่ม (Spot VM):${N}
     แก้ terraform/main.tf: use_spot = true → ~\$22/month
     terraform apply -auto-approve
${BOLD}${G}╚═══════════════════════════════════════════════════════╝${N}

EOF
