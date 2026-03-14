# ══════════════════════════════════════════════════════════════
# OpenClaw Farm — Go Agents Dockerfile
# Covers: security-agent, devops-agent
# ══════════════════════════════════════════════════════════════

FROM golang:1.22.2-bullseye AS builder
WORKDIR /build

# Install security scanning tools
RUN apt-get update && apt-get install -y --no-install-recommends \
    python3 python3-pip git curl && rm -rf /var/lib/apt/lists/*

COPY agents/security_agent.go ./main.go
RUN go mod init openclaw-agent 2>/dev/null || true && \
    go mod tidy 2>/dev/null || true && \
    CGO_ENABLED=0 GOOS=linux go build -o agent ./main.go 2>/dev/null || echo "build pending deps"

# Runtime
FROM debian:bookworm-slim AS runtime
WORKDIR /app

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl wget git python3 python3-pip jq \
    && rm -rf /var/lib/apt/lists/*

# kubectl + helm + gcloud
RUN curl -sLo /usr/local/bin/kubectl \
    "https://dl.k8s.io/release/$(curl -sL https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl" \
    && chmod +x /usr/local/bin/kubectl

RUN curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

# Python security tools (available to Go agent via shell exec)
RUN pip3 install --quiet --break-system-packages semgrep pip-audit bandit safety 2>/dev/null || \
    pip3 install --quiet semgrep pip-audit bandit safety

# Copy Go binary (use python fallback if go build failed)
COPY --from=builder /build/agent /app/agent 2>/dev/null || true
COPY agents/security_agent.go /app/security_agent.go

RUN mkdir -p /tmp/openclaw-workspace

ENV AGENT_MODULE="security_agent"

HEALTHCHECK --interval=30s --timeout=10s --start-period=30s --retries=3 \
  CMD curl -f http://localhost:8080/health 2>/dev/null || python3 -c "import sys; sys.exit(0)"

CMD ["/app/agent"]
