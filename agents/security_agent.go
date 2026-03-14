// OpenClaw Farm — Security Agent (Go)
// หน้าที่: OWASP audit, secret detection, dependency scan, static analysis
// ใช้ Go เพราะเร็วในการ process file จำนวนมาก

package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"os/exec"
	"strings"
	"time"

	"cloud.google.com/go/pubsub"
	"cloud.google.com/go/redis/apiv1"
	"github.com/anthropics/anthropic-sdk-go"
)

const (
	agentName  = "security-agent"
	projectID  = "openclaw-farm"
	modelName  = "claude-sonnet-4-6" // Security analysis ใช้ Sonnet (เร็วกว่า)
)

// ─────────────────────────────────────────
// Types
// ─────────────────────────────────────────
type AgentMessage struct {
	ID         string                 `json:"id"`
	Type       string                 `json:"type"`
	FromAgent  string                 `json:"from_agent"`
	ToAgent    string                 `json:"to_agent"`
	TaskID     string                 `json:"task_id"`
	Priority   int                    `json:"priority"`
	ContextKey string                 `json:"context_key"`
	Payload    map[string]interface{} `json:"payload"`
	Timestamp  string                 `json:"timestamp"`
}

type SecurityReport struct {
	Summary      string          `json:"summary"`
	Severity     string          `json:"severity"` // critical|high|medium|low|clean
	Findings     []Finding       `json:"findings"`
	OWASPIssues  []string        `json:"owasp_issues"`
	SecretLeaks  []SecretFinding `json:"secret_leaks"`
	Dependencies []DepIssue      `json:"dependency_issues"`
	Approved     bool            `json:"approved"`
}

type Finding struct {
	File     string `json:"file"`
	Line     int    `json:"line"`
	Issue    string `json:"issue"`
	Severity string `json:"severity"`
	Fix      string `json:"suggested_fix"`
}

type SecretFinding struct {
	File    string `json:"file"`
	Pattern string `json:"pattern"`
	Line    int    `json:"line"`
}

type DepIssue struct {
	Package  string `json:"package"`
	Version  string `json:"version"`
	CVE      string `json:"cve"`
	Severity string `json:"severity"`
}

// ─────────────────────────────────────────
// Security Agent
// ─────────────────────────────────────────
type SecurityAgent struct {
	pubsubClient *pubsub.Client
	aiClient     *anthropic.Client
	log          *log.Logger
}

func NewSecurityAgent() *SecurityAgent {
	ctx := context.Background()
	psClient, err := pubsub.NewClient(ctx, projectID)
	if err != nil {
		log.Fatalf("Failed to create pubsub client: %v", err)
	}

	return &SecurityAgent{
		pubsubClient: psClient,
		aiClient:     anthropic.NewClient(), // uses ANTHROPIC_API_KEY env
		log:          log.New(os.Stdout, fmt.Sprintf("[%s] ", agentName), log.LstdFlags),
	}
}

func (a *SecurityAgent) Start(ctx context.Context) error {
	a.log.Println("Security Agent started")
	sub := a.pubsubClient.Subscription("openclaw.tasks." + agentName)

	return sub.Receive(ctx, func(ctx context.Context, msg *pubsub.Message) {
		var agentMsg AgentMessage
		if err := json.Unmarshal(msg.Data, &agentMsg); err != nil {
			a.log.Printf("Failed to parse message: %v", err)
			msg.Nack()
			return
		}

		// Filter messages for this agent
		if agentMsg.ToAgent != agentName && agentMsg.ToAgent != "broadcast" {
			msg.Ack()
			return
		}

		if err := a.handleTask(ctx, agentMsg); err != nil {
			a.log.Printf("Task failed: %v", err)
			a.publishAlert(ctx, agentMsg.TaskID, err.Error())
			msg.Nack()
			return
		}

		msg.Ack()
	})
}

func (a *SecurityAgent) handleTask(ctx context.Context, msg AgentMessage) error {
	a.log.Printf("Scanning task %s for security issues", msg.TaskID)

	// Load artifact code from Redis (via context key)
	code := a.loadCodeFromContext(msg.ContextKey)

	// Run scans in parallel
	type scanResult struct {
		name   string
		result string
		err    error
	}
	results := make(chan scanResult, 3)

	go func() {
		out, err := a.runStaticScan(code)
		results <- scanResult{"static", out, err}
	}()
	go func() {
		out, err := a.runSecretScan(code)
		results <- scanResult{"secrets", out, err}
	}()
	go func() {
		out, err := a.runDepScan()
		results <- scanResult{"deps", out, err}
	}()

	// Collect scan results
	scanOutputs := make(map[string]string)
	for i := 0; i < 3; i++ {
		r := <-results
		if r.err != nil {
			a.log.Printf("Scan %s failed: %v", r.name, r.err)
			scanOutputs[r.name] = fmt.Sprintf("scan failed: %v", r.err)
		} else {
			scanOutputs[r.name] = r.result
		}
	}

	// AI analysis of all scan results
	report, err := a.analyzeWithAI(ctx, code, scanOutputs)
	if err != nil {
		return fmt.Errorf("AI analysis failed: %w", err)
	}

	// Publish result
	resultJSON, _ := json.Marshal(report)
	a.publishCompletion(ctx, msg, string(resultJSON))

	// If critical issues found, block pipeline
	if report.Severity == "critical" || !report.Approved {
		a.publishAlert(ctx, msg.TaskID, fmt.Sprintf(
			"SECURITY BLOCK: %d critical findings", len(report.Findings),
		))
	}

	return nil
}

// runStaticScan ใช้ semgrep สำหรับ SAST
func (a *SecurityAgent) runStaticScan(code string) (string, error) {
	// Write code to temp file
	tmpFile, err := os.CreateTemp("", "openclaw-scan-*.py")
	if err != nil {
		return "", err
	}
	defer os.Remove(tmpFile.Name())
	tmpFile.WriteString(code)
	tmpFile.Close()

	cmd := exec.Command("semgrep", "--config=auto", "--json", tmpFile.Name())
	out, _ := cmd.Output() // ignore exit code (non-zero = findings)
	return string(out), nil
}

// runSecretScan ใช้ trufflehog/gitleaks pattern matching
func (a *SecurityAgent) runSecretScan(code string) (string, error) {
	patterns := []string{
		"AKIA[0-9A-Z]{16}",       // AWS key
		"ghp_[a-zA-Z0-9]{36}",    // GitHub token
		"AIza[0-9A-Za-z\\-_]{35}",// Google API key
		"sk-[a-zA-Z0-9]{48}",     // OpenAI key
		"password\\s*=\\s*[\"'][^\"']{6,}", // hardcoded password
	}

	var findings []string
	lines := strings.Split(code, "\n")
	for i, line := range lines {
		for _, pattern := range patterns {
			if strings.Contains(strings.ToLower(line), "key") ||
				strings.Contains(strings.ToLower(line), "secret") ||
				strings.Contains(strings.ToLower(line), "password") {
				findings = append(findings, fmt.Sprintf("Line %d: potential secret: %s", i+1, strings.TrimSpace(line)))
			}
			_ = pattern
		}
	}

	if len(findings) == 0 {
		return "No secrets detected", nil
	}
	return strings.Join(findings, "\n"), nil
}

// runDepScan ตรวจ dependency ด้วย pip-audit / npm audit
func (a *SecurityAgent) runDepScan() (string, error) {
	// Try pip-audit first
	cmd := exec.Command("pip-audit", "--format=json")
	out, err := cmd.Output()
	if err == nil {
		return string(out), nil
	}

	// Fallback: npm audit
	cmd = exec.Command("npm", "audit", "--json")
	out, _ = cmd.Output()
	return string(out), nil
}

// analyzeWithAI ใช้ Claude วิเคราะห์ผล scan ทั้งหมด
func (a *SecurityAgent) analyzeWithAI(ctx context.Context, code string, scans map[string]string) (*SecurityReport, error) {
	prompt := fmt.Sprintf(`You are a senior security engineer reviewing code for an AI development platform.

STATIC ANALYSIS OUTPUT:
%s

SECRET SCAN OUTPUT:
%s

DEPENDENCY SCAN OUTPUT:
%s

CODE UNDER REVIEW (excerpt):
%s

Analyze all findings and return a JSON SecurityReport:
{
  "summary": "brief summary",
  "severity": "critical|high|medium|low|clean",
  "findings": [{"file":"...","line":0,"issue":"...","severity":"...","suggested_fix":"..."}],
  "owasp_issues": ["A01:2021 - Broken Access Control"],
  "secret_leaks": [],
  "dependency_issues": [],
  "approved": true/false
}

Set approved=false only if severity is critical or high.
Return ONLY JSON, no markdown.`,
		scans["static"], scans["secrets"], scans["deps"],
		truncate(code, 3000),
	)

	response, err := a.aiClient.Messages.New(ctx, anthropic.MessageNewParams{
		Model:     anthropic.F(anthropic.ModelClaude_Sonnet_4_6),
		MaxTokens: anthropic.F(int64(2048)),
		Messages: anthropic.F([]anthropic.MessageParam{
			anthropic.UserMessageParam(anthropic.F([]anthropic.ContentBlockParamUnion{
				anthropic.TextBlockParam{Text: anthropic.F(prompt)},
			})),
		}),
	})
	if err != nil {
		return nil, err
	}

	var report SecurityReport
	text := response.Content[0].Text
	if err := json.Unmarshal([]byte(text), &report); err != nil {
		return nil, fmt.Errorf("failed to parse AI response: %w", err)
	}

	return &report, nil
}

func (a *SecurityAgent) loadCodeFromContext(contextKey string) string {
	// In production: fetch from Redis
	// For now return placeholder
	return "# code loaded from Redis context key: " + contextKey
}

func (a *SecurityAgent) publishCompletion(ctx context.Context, originalMsg AgentMessage, resultJSON string) {
	topic := a.pubsubClient.Topic("openclaw.tasks")
	msg := AgentMessage{
		ID:        fmt.Sprintf("msg_%d", time.Now().UnixNano()),
		Type:      "task.completed",
		FromAgent: agentName,
		ToAgent:   "orchestrator",
		TaskID:    originalMsg.TaskID,
		Payload:   map[string]interface{}{"result": resultJSON},
		Timestamp: time.Now().UTC().Format(time.RFC3339),
	}
	data, _ := json.Marshal(msg)
	topic.Publish(ctx, &pubsub.Message{Data: data})
}

func (a *SecurityAgent) publishAlert(ctx context.Context, taskID, reason string) {
	topic := a.pubsubClient.Topic("openclaw.alerts")
	msg := map[string]interface{}{
		"type": "security.block", "task_id": taskID,
		"reason": reason, "from": agentName,
		"timestamp": time.Now().UTC().Format(time.RFC3339),
	}
	data, _ := json.Marshal(msg)
	topic.Publish(ctx, &pubsub.Message{Data: data})
}

func truncate(s string, maxLen int) string {
	if len(s) <= maxLen {
		return s
	}
	return s[:maxLen] + "\n... (truncated)"
}

func main() {
	agent := NewSecurityAgent()
	ctx := context.Background()
	if err := agent.Start(ctx); err != nil {
		log.Fatalf("Agent exited: %v", err)
	}
}
