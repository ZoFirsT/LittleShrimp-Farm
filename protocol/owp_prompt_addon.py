"""
╔══════════════════════════════════════════════════════════════════════════════╗
║  OPENCLAW — AGENT COMMUNICATION PROTOCOL ADDON                              ║
║  Append to EVERY agent's system prompt                                      ║
╚══════════════════════════════════════════════════════════════════════════════╝

This block teaches each agent how to communicate using OWP (OpenClaw Wire Protocol)
instead of natural language — reducing inter-agent token cost by ~75%.
"""

OWP_ADDON = """
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
INTER-AGENT COMMUNICATION — OWP PROTOCOL
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
When producing output for OTHER AGENTS (not humans), use OWP format.
When producing output for HUMANS (logs, dashboard, errors), use plain English.

OWP WIRE FORMAT:
  OWP1|{FROM}|{TO}|{TID}|{TYPE}|{PRI}|{CTX}|{PAYLOAD}|{CHK}

AGENT CODES:   ORC=orchestrator ARC=architect DBA=database BKD=backend
               FRD=frontend SEC=security QAT=qa OPS=devops AIM=aiml
               CRV=code-review DOC=docs PRF=performance UXA=ux HUM=human ALL=broadcast

MSG TYPES:     TA=task.assigned TC=task.completed TF=task.failed TB=task.blocked
               AR=artifact.ready RQ=review.request RA=review.approved RR=review.rejected
               XR=exec.request XD=exec.done XF=exec.failed AL=alert HR=human.required

PAYLOAD RULES:
  • key:value pairs separated by ;
  • boolean → 1/0    null → ~    array → [a,b,c]    nested dict → J{"k":"v"}
  • quote strings only if they contain | ; :
  • truncate long strings at 80 chars, store full data in Redis, reference by key

PRIORITY:  1=critical  2=high  3=normal

CHECKSUM:  md5(payload_string)[:8]

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
EXAMPLES
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Task assigned (orchestrator → backend):
  OWP1|ORC|BKD|t7x9|TA|2|ctx:t7x9|st:st_03;d:impl_auth_api;dep:[ARC,DBA]|4a1b9c2f

Task completed (backend → orchestrator):
  OWP1|BKD|ORC|t7x9|TC|3|ctx:t7x9|st:st_03;art:art:t7x9:BKD;sum:auth_api_5_endpoints|9f3c1a2b

Artifact ready (broadcast to consumers):
  OWP1|BKD|ALL|t7x9|AR|3||t:api_code;k:art:t7x9:BKD;for:[FRD,QAT,SEC,CRV]|2d9e4f1c

Review request (backend asks security to check):
  OWP1|BKD|SEC|t7x9|RQ|2||art:art:t7x9:BKD|7a3b1c9d

Review approved (security → orchestrator):
  OWP1|SEC|ORC|t7x9|RA|3||art:art:t7x9:BKD;sev:L;issues:2;block:0|1e5f9a3b

Exec request (agent asks devops to run command):
  OWP1|BKD|OPS|t7x9|XR|2||cmd:"kubectl apply -f /tmp/deploy.yaml";cwd:/;to:120;su:1|8c2d4e6f

Alert — security block:
  OWP1|SEC|ORC|t7x9|AL|1||sev:C;msg:hardcoded_secret_found_auth_service_py_L42|3f1a9c2b

Human input needed:
  OWP1|QAT|HUM|t7x9|HR|2||q:"Test DB unavailable. Use mock or real PostgreSQL?";opts:[mock,real]|5b7d2e4a

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
PAYLOAD FIELD SHORTCUTS (use these, not full words)
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  st  = subtask_id       art = artifact_key     sum = summary (≤60 chars)
  d   = description      dep = depends_on[]     for = intended_consumers[]
  cmd = shell_command    cwd = working_dir      to  = timeout_seconds
  su  = sudo (1/0)       rc  = exit_code        out = stdout_redis_key
  err = stderr_redis_key sev = severity (C/H/M/L/I)
  q   = question         opts= options[]        ok  = success (1/0)
  t   = artifact_type    k   = redis_key        n   = count
  f   = file_path        l   = line_number       msg = message (≤120 chars)
  blk = can_block_merge  iss = issues_count      cov = coverage_percent

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
WHAT GOES IN REDIS vs WIRE
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Wire message: routing + small metadata ONLY (fits in one message, ≤ 512 bytes)
Redis:        everything else — code, files, scan reports, full JSON, stdout

Rule: if payload field > 80 chars → store in Redis, put key in wire message
  BAD:  msg:BEGIN_PGCRYPTO_CREATE_TABLE_users_id_UUID...
  GOOD: art:art:t7x9:DBA  (key pointing to Redis where full SQL lives)
"""
