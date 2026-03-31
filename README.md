# access-reviewer

Automated identity access review pipeline — extracts GitHub org permissions, compares against access policy, flags violations, creates remediation issues, and generates compliance audit trails for SOC 2 / ISO 27001 evidence.

## Workflow Diagram

```
access-review workflow:
─────────────────────────────────────────────────────────────────────

  [extract-members]          gh api: org members, outside collabs, teams
         │
  [extract-permissions]      gh api: team members, team repos, repo collaborators
         │
  [normalize-access]         extractor agent: builds unified access maps per user + repo
         │
  [compare-policy]           policy-comparator agent: finds all violations
         │
         ├─ compliant ──────────────────────────────────────┐
         │                                                   │
         └─ violations-found                                 │
                │                                            │
         [classify-violations]    ──escalate──► [compare-policy]
                │                               (max 2 rework)
                └─ proceed                                   │
                        │                                    │
                   [generate-reports] ◄──────────────────────┘
                        │
                   [triage-remediation]
                        │
                        ├─ skip-issues ──► end
                        │
                        └─ create-issues
                                │
                         [create-remediation-issues] ──► end

drift-check workflow (lightweight, mid-cycle):
─────────────────────────────────────────────

  [extract-current-state]    members + team memberships only (no per-repo)
         │
  [detect-drift]             policy-comparator: compare against memory MCP baseline
         │
         ├─ stable ──► end
         └─ drift-detected ──► end (report written to output/drift-report.md)
```

## Quick Start

```bash
cd examples/access-reviewer

# Configure your org
edit config/org-config.yaml   # Set org name, sensitive repos
edit config/access-policy.yaml # Define who should have access to what

# Set required environment variables
export GITHUB_TOKEN=ghp_...   # GitHub PAT with read:org scope

# Run a full access review
ao daemon start
ao workflow run access-review

# Or run a quick drift check
ao workflow run drift-check

# Schedule: runs automatically (weekly Monday 9am + 1st of month 9am)
ao daemon start --autonomous
```

## Agents

| Agent | Model | Role |
|---|---|---|
| **extractor** | claude-haiku-4-5 | Reads raw GitHub API JSON and builds normalized access maps per user and per repo |
| **policy-comparator** | claude-sonnet-4-6 | Compares access maps against policy rules, identifies all violations, saves baselines to memory MCP |
| **violation-classifier** | claude-sonnet-4-6 | Assigns severity (critical/high/medium/low), remediation action, and urgency to each violation |
| **remediation-writer** | claude-haiku-4-5 | Creates templated GitHub issues for violations, deduplicates against issue tracker |
| **compliance-reporter** | claude-sonnet-4-6 | Generates formal compliance audit trail, executive summary, access matrix, and remediation tracker |

## AO Features Demonstrated

1. **Command phases with real CLIs** — `gh api` for all GitHub permission extraction
2. **Multi-agent pipeline** — 5 specialized agents with distinct responsibilities
3. **Multi-model routing** — Haiku for fast data normalization and issue creation, Sonnet for policy analysis and compliance reporting
4. **Decision contracts** — Policy comparison emits `violations-found`/`compliant`, classifier emits `escalate`/`proceed`, triage emits `create-issues`/`skip-issues`
5. **Rework loops** — Violation classifier can escalate back to policy comparison (max 2 attempts)
6. **Verdict-based routing** — `compliant` verdict skips classification and goes straight to report generation
7. **Scheduled automation** — Weekly reviews (Monday 9am) + monthly compliance reports (1st of month)
8. **Memory MCP for baselines** — Access snapshots persisted across runs for drift detection and trend reporting
9. **Dual workflows** — Full `access-review` (all phases) + lightweight `drift-check` (mid-cycle monitoring)
10. **GitHub MCP integration** — `gh-cli-mcp` creates remediation issues with deduplication

## Requirements

| Requirement | Purpose |
|---|---|
| `GITHUB_TOKEN` env var | GitHub PAT with `read:org`, `repo` scopes for `gh api` calls and issue creation |
| `gh` CLI installed | Used by command phases for GitHub API extraction |
| `python3` installed | Used by shell scripts for JSON processing |
| `bc` installed | Used by shell scripts for delay calculations |

### MCP Servers (auto-installed via npx)

- `@modelcontextprotocol/server-filesystem` — agents read/write data files
- `@modelcontextprotocol/server-memory` — persistent access baselines across runs
- `@modelcontextprotocol/server-sequential-thinking` — structured reasoning for complex policy comparisons
- `gh-cli-mcp` — GitHub issue creation for remediation tickets

## Directory Structure

```
examples/access-reviewer/
├── .ao/workflows/
│   ├── agents.yaml          # 5 agent profiles
│   ├── phases.yaml          # 10 phases (8 for access-review, 2 for drift-check)
│   ├── workflows.yaml       # access-review + drift-check workflows
│   ├── mcp-servers.yaml     # filesystem, memory, sequential-thinking, github
│   └── schedules.yaml       # weekly + monthly cron triggers
├── config/
│   ├── org-config.yaml      # Org name, scan settings, sensitive repos
│   ├── access-policy.yaml   # Who should have access to what
│   └── issue-templates.yaml # GitHub issue templates per violation type
├── scripts/
│   ├── extract-members.sh   # Fetches org members, outside collabs, teams
│   ├── extract-permissions.sh # Fetches team memberships and repo access
│   └── extract-drift.sh     # Lightweight extraction for drift-check
├── data/
│   ├── raw/                 # Raw GitHub API responses (written by scripts)
│   ├── access-maps/         # Normalized access maps (written by extractor)
│   ├── violations/          # Violation objects + classified violations
│   ├── history/             # Historical review snapshots
│   └── issue-tracker.json   # Deduplication log for created issues
├── output/                  # Generated compliance documents
├── CLAUDE.md
└── README.md
```

## Sample Output

After a full review, you'll find:

- `output/compliance-report.md` — Formal audit trail with findings table, compliance score, and sign-off section
- `output/executive-summary.md` — One-page summary for CISO/CTO
- `output/access-matrix.md` — Full user×repo permission matrix with violations marked
- `output/remediation-tracker.md` — Prioritized remediation action list with issue links
- GitHub Issues created for critical and high severity violations
