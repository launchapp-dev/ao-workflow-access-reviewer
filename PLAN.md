# Access Review & Compliance Pipeline — Build Plan

## Overview

Identity access review pipeline for GitHub organizations — extracts current permissions
from org teams and repository access, compares against a documented access policy (who
should have access to what), flags violations (over-privileged users, stale access,
orphaned accounts), generates remediation tickets as GitHub issues, produces compliance
audit trail documents, and maintains access baseline snapshots for drift detection.

All permission extraction uses `gh` CLI commands (command phases). Agent phases handle
policy comparison, violation classification, remediation, and compliance reporting.
Memory MCP stores access baselines for historical drift detection across runs.

---

## Agents (5)

| Agent | Model | Role |
|---|---|---|
| **extractor** | claude-haiku-4-5 | Normalizes raw gh API permission data into structured access maps |
| **policy-comparator** | claude-sonnet-4-6 | Compares current access against policy, identifies violations |
| **violation-classifier** | claude-sonnet-4-6 | Classifies violations by severity, determines remediation actions |
| **remediation-writer** | claude-haiku-4-5 | Creates GitHub issues for access violations |
| **compliance-reporter** | claude-sonnet-4-6 | Generates compliance audit trails and access review reports |

### MCP Servers Used by Agents

- **filesystem** — all agents read/write JSON/markdown data files
- **github** (gh-cli-mcp) — remediation-writer creates issues; extractor could query additional data
- **memory** — policy-comparator and compliance-reporter use for baseline snapshots and drift detection
- **sequential-thinking** — policy-comparator and violation-classifier use for complex multi-user reasoning

---

## Workflows (2)

### 1. `access-review` (primary — triggered per review cycle)

Full access review: org permissions in → violation reports + compliance docs + remediation issues out.

**Phases:**

1. **extract-members** (command)
   - Command: `bash scripts/extract-members.sh`
   - Runs `gh api orgs/{org}/members --paginate` to list all org members
   - Runs `gh api orgs/{org}/outside_collaborators --paginate` to list outside collaborators
   - Runs `gh api orgs/{org}/teams --paginate` to list all teams
   - Writes `data/raw/org-members.json`, `data/raw/outside-collaborators.json`, `data/raw/teams.json`
   - Org name read from `config/org-config.yaml`

2. **extract-permissions** (command)
   - Command: `bash scripts/extract-permissions.sh`
   - For each team: `gh api orgs/{org}/teams/{slug}/members --paginate` — team membership
   - For each team: `gh api orgs/{org}/teams/{slug}/repos --paginate` — team repo access + permission level
   - For each repo: `gh api repos/{org}/{repo}/collaborators --paginate --jq '.[] | {login, role_name, permissions}'` — direct collaborators
   - Writes `data/raw/team-members/{team-slug}.json`, `data/raw/team-repos/{team-slug}.json`
   - Writes `data/raw/repo-collaborators/{repo-name}.json`
   - Handles rate limiting with delays between calls

3. **normalize-access** (agent: extractor)
   - Reads all raw data from `data/raw/`
   - Builds a unified access map per user:
     - `login`: GitHub username
     - `org_role`: "admin" | "member"
     - `teams[]`: `{team_slug, team_role}` (maintainer/member)
     - `repo_access[]`: `{repo, permission, source}` (source = "team:team-slug" | "direct" | "org-admin")
     - `is_outside_collaborator`: boolean
     - `last_activity`: most recent push/PR/commit timestamp if available
   - Builds a unified access map per repo:
     - `repo_name`: string
     - `users[]`: `{login, permission, source}`
   - Writes `data/access-maps/by-user/{login}.json`
   - Writes `data/access-maps/by-repo/{repo-name}.json`
   - Writes `data/access-maps/summary.json` with totals (users, repos, teams, admin count)

4. **compare-policy** (agent: policy-comparator)
   - Reads access maps from `data/access-maps/`
   - Reads access policy from `config/access-policy.yaml`
   - Uses memory MCP to load previous baseline (`access-baseline-latest`)
   - Compares current state against policy rules:
     - **Over-privileged**: user has admin/write when policy says read-only or no access
     - **Under-privileged**: user should have access per policy but doesn't (informational, not a violation)
     - **Stale access**: user hasn't been active in >90 days but still has write/admin
     - **Orphaned accounts**: users not in any team and not in the access policy
     - **Policy drift**: permissions changed since last baseline
     - **Outside collaborator review**: any outside collaborators with write+ access
   - Decision contract: `verdict` (violations-found | compliant), `reasoning`, `violation_count`, `critical_count`
   - Writes `data/violations/all-violations.json` (array of violation objects)
   - Writes `data/violations/by-severity/{critical|high|medium|low}.json`
   - Saves current access snapshot to memory MCP as new baseline

5. **classify-violations** (agent: violation-classifier)
   - Reads `data/violations/all-violations.json`
   - For each violation, assigns:
     - **Severity**: critical | high | medium | low
       - Critical: org admin who shouldn't be, outside collaborator with admin, orphaned admin account
       - High: over-privileged write access to sensitive repos, stale admin accounts
       - Medium: stale write access, over-privileged on non-sensitive repos
       - Low: minor policy drift, missing team membership alignment
     - **Remediation action**: remove_access | downgrade_permission | add_to_team | remove_from_org | review_needed
     - **Urgency**: immediate (critical) | next_sprint (high) | scheduled (medium/low)
   - Decision contract: `verdict` (escalate | proceed), `reasoning`
     - `escalate` → back to compare-policy (if classification seems inconsistent with data)
     - `proceed` → generate-reports
   - Writes `data/violations/classified-violations.json`
   - Writes `data/violations/remediation-plan.json`

6. **generate-reports** (agent: compliance-reporter)
   - Reads classified violations and access maps
   - Reads previous baseline from memory MCP for trend comparison
   - Generates:
     - `output/compliance-report.md` — formal compliance audit trail document:
       - Review period, reviewer (automated), methodology
       - Summary statistics: total users reviewed, violations found by severity
       - Detailed findings table with user, repo, violation type, severity, remediation
       - Compliance score: % of access grants that match policy
       - Trend: drift since last review
       - Sign-off section (for manual approval)
     - `output/executive-summary.md` — one-page summary for leadership:
       - Key metrics, risk areas, recommended actions
     - `output/access-matrix.md` — full user×repo permission matrix as markdown table
     - `output/remediation-tracker.md` — prioritized list of remediation actions
   - Saves historical snapshot to `data/history/{date}-review.json`
   - Capabilities: writes_files, mutates_state

7. **triage-remediation** (agent: violation-classifier)
   - Reads `data/violations/classified-violations.json`
   - Decides which violations should get GitHub issues:
     - Always: critical and high severity
     - Conditionally: medium severity if >5 violations of same type
     - Skip: low severity (tracked in compliance report only)
   - Deduplicates against `data/issue-tracker.json`
   - Decision contract: `verdict` (create-issues | skip-issues), `reasoning`, `issues_to_create[]`

8. **create-remediation-issues** (agent: remediation-writer)
   - Creates GitHub issues for access violations
   - Uses templates from `config/issue-templates.yaml`
   - Labels: "access-review", "automated", + severity label
   - Assigns to repo admin or team maintainer when possible
   - Records in `data/issue-tracker.json`
   - Capabilities: writes_files, mutates_state, requires_commit

### 2. `drift-check` (lightweight — on-demand or scheduled mid-cycle)

Quick drift detection between full reviews.

**Phases:**

1. **extract-current-state** (command)
   - Same extraction scripts but faster — only members and team memberships (skip per-repo collaborators)
   - Command: `bash scripts/extract-drift.sh`

2. **detect-drift** (agent: policy-comparator)
   - Compares current state against baseline in memory MCP
   - Only reports NEW changes since last full review
   - Writes `output/drift-report.md`
   - Decision contract: `verdict` (drift-detected | stable), `reasoning`, `changes_count`

---

## Phase Routing

### `access-review` workflow
```
extract-members → extract-permissions → normalize-access → compare-policy
    ↓ (violations-found)                    ↓ (compliant → skip to generate-reports)
classify-violations
    ↓ (proceed)          ↓ (escalate → compare-policy, max 2)
generate-reports → triage-remediation
    ↓ (create-issues)     ↓ (skip-issues → end)
create-remediation-issues → end
```

### `drift-check` workflow
```
extract-current-state → detect-drift → end
```

---

## Data Model

### Config Files (static — maintained by org admins)

| File | Content |
|---|---|
| `config/org-config.yaml` | Org name, scan settings, stale threshold, sensitive repo list |
| `config/access-policy.yaml` | Who should have access to what — teams, repos, permission levels |
| `config/issue-templates.yaml` | GitHub issue body templates by violation type |

### Data Files (mutable — written by agents/scripts)

| File | Content | Writers |
|---|---|---|
| `data/raw/org-members.json` | All org members | extract-members |
| `data/raw/outside-collaborators.json` | Outside collaborators | extract-members |
| `data/raw/teams.json` | All teams | extract-members |
| `data/raw/team-members/{slug}.json` | Members per team | extract-permissions |
| `data/raw/team-repos/{slug}.json` | Repos per team + permissions | extract-permissions |
| `data/raw/repo-collaborators/{repo}.json` | Direct collaborators per repo | extract-permissions |
| `data/access-maps/by-user/{login}.json` | Unified access per user | extractor |
| `data/access-maps/by-repo/{repo}.json` | Unified access per repo | extractor |
| `data/access-maps/summary.json` | Totals: users, repos, teams, admins | extractor |
| `data/violations/all-violations.json` | All policy violations | policy-comparator |
| `data/violations/by-severity/*.json` | Violations grouped by severity | policy-comparator |
| `data/violations/classified-violations.json` | Violations with severity + remediation | violation-classifier |
| `data/violations/remediation-plan.json` | Prioritized remediation actions | violation-classifier |
| `data/history/{date}-review.json` | Historical review snapshots | compliance-reporter |
| `data/issue-tracker.json` | Created issues log (dedup) | remediation-writer |

### Output Files (generated artifacts)

| File | Content |
|---|---|
| `output/compliance-report.md` | Formal compliance audit trail |
| `output/executive-summary.md` | One-page leadership summary |
| `output/access-matrix.md` | Full user×repo permission matrix |
| `output/remediation-tracker.md` | Prioritized remediation actions |
| `output/drift-report.md` | Mid-cycle drift detection report |

---

## Command Phase Scripts (3)

### `scripts/extract-members.sh`
- Reads org from `config/org-config.yaml`
- Fetches org members, outside collaborators, teams via `gh api`
- Writes raw JSON to `data/raw/`
- Creates required directories
- Exit 0 always — logs per-endpoint errors

### `scripts/extract-permissions.sh`
- Reads team list from `data/raw/teams.json` and repo list
- For each team: fetches members and repo access
- For each repo: fetches direct collaborators
- Rate limiting: 0.5s delay between API calls
- Writes to `data/raw/team-members/`, `data/raw/team-repos/`, `data/raw/repo-collaborators/`
- Exit 0 always

### `scripts/extract-drift.sh`
- Lightweight extraction: only members and team memberships (skips per-repo collaborators)
- Used for the `drift-check` workflow
- Writes same format as extract-members.sh + extract-permissions.sh (subset)

---

## Schedules

| Schedule | Cron | Workflow |
|---|---|---|
| `weekly-access-review` | `0 9 * * 1` (Monday 9am) | access-review |
| `monthly-compliance-report` | `0 9 1 * *` (1st of month, 9am) | access-review |

(`drift-check` is triggered on-demand or can be added as a mid-week schedule)

---

## AO Features Demonstrated

1. **Command phases with real CLIs** — `gh api` for all GitHub permission extraction
2. **Multi-agent pipeline** — 5 specialized agents: extractor, policy-comparator, violation-classifier, remediation-writer, compliance-reporter
3. **Multi-model routing** — Haiku for fast data normalization and issue creation, Sonnet for policy analysis and compliance reporting
4. **Decision contracts** — Policy compliance verdict, violation classification, remediation triage
5. **Rework loops** — Classification can escalate back to comparison (max 2 attempts)
6. **Scheduled automation** — Weekly reviews + monthly compliance reports via cron
7. **GitHub MCP integration** — remediation-writer creates issues via gh-cli-mcp
8. **Memory MCP for baselines** — Access baselines stored in memory MCP for drift detection across runs
9. **Dual workflows** — Full access-review + lightweight drift-check for mid-cycle monitoring
10. **Compliance output** — Formal audit trails suitable for SOC 2 / ISO 27001 evidence

---

## Sample Data

### Sample Org Config (`config/org-config.yaml`)
```yaml
org: launchapp-dev
scan_options:
  stale_access_threshold_days: 90
  max_repos: 200
  rate_limit_delay_ms: 500
sensitive_repos:
  - infrastructure
  - secrets-manager
  - production-config
  - billing-service
exclude_repos:
  - "*.github.io"
  - "archive-*"
```

### Sample Access Policy (`config/access-policy.yaml`)
```yaml
# Access policy defines who SHOULD have access to what.
# The pipeline compares actual state against this policy.

org_admins:
  allowed:
    - cto-user
    - platform-lead
    - security-lead
  max_count: 5

teams:
  engineering:
    repos:
      - pattern: "ao-*"
        permission: write
      - pattern: "docs-*"
        permission: read
    members_source: "auto"  # managed externally, just validate membership

  security:
    repos:
      - pattern: "*"
        permission: read
      - pattern: "security-*"
        permission: admin
    max_members: 10

  contractors:
    repos:
      - pattern: "project-alpha-*"
        permission: write
    require_outside_collaborator: true
    max_stale_days: 30  # stricter for contractors

rules:
  - name: no_direct_admin
    description: "No direct admin access — must go through teams"
    check: "no user has direct admin on any repo (except org admins)"
    severity: critical

  - name: no_stale_admins
    description: "Admin accounts must be active"
    check: "all admins active within 90 days"
    severity: high

  - name: outside_collab_review
    description: "Outside collaborators must be reviewed"
    check: "all outside collaborators listed in policy"
    severity: high

  - name: team_alignment
    description: "All repo access should go through teams"
    check: "direct repo collaborators should be in a team"
    severity: medium
```

### Sample Issue Template (`config/issue-templates.yaml`)
```yaml
templates:
  over_privileged:
    title: "[Access Review] Over-privileged access: {{user}} on {{repo}}"
    labels: ["access-review", "security", "automated"]
    body: |
      ## Access Violation Detected

      **User:** @{{user}}
      **Repository:** {{repo}}
      **Current Permission:** {{current_permission}}
      **Policy Permission:** {{expected_permission}}
      **Severity:** {{severity}}

      ## Details
      {{details}}

      ## Recommended Remediation
      {{remediation}}

      ## Compliance Reference
      - Policy rule: {{rule_name}}
      - Review date: {{review_date}}
      - Review ID: {{review_id}}

      ---
      *Generated by [access-reviewer](https://github.com/launchapp-dev/ao-example-access-reviewer)*

  stale_access:
    title: "[Access Review] Stale access: {{user}} — inactive {{days_inactive}} days"
    labels: ["access-review", "maintenance", "automated"]
    body: |
      ## Stale Access Detected

      **User:** @{{user}}
      **Last Activity:** {{last_activity}} ({{days_inactive}} days ago)
      **Repos with Write+ Access:** {{repo_count}} repositories
      **Severity:** {{severity}}

      ## Affected Repositories
      {{repo_list}}

      ## Recommended Remediation
      - Review whether this user still needs access
      - If inactive, downgrade to read-only or remove access
      - Contact user's manager for confirmation

      ---
      *Generated by [access-reviewer](https://github.com/launchapp-dev/ao-example-access-reviewer)*

  orphaned_account:
    title: "[Access Review] Orphaned account: {{user}} — not in any team or policy"
    labels: ["access-review", "security", "automated", "critical"]
    body: |
      ## Orphaned Account Detected

      **User:** @{{user}}
      **Org Role:** {{org_role}}
      **Direct Repo Access:** {{repo_count}} repositories
      **Team Memberships:** None

      ## Details
      This user is a member of the org but is not assigned to any team and
      is not listed in the access policy. This may indicate:
      - A former employee whose access was not fully revoked
      - A contractor whose team assignment was missed
      - A bot account that should be documented in policy

      ## Recommended Remediation
      1. Verify the user's current role and need for access
      2. Assign to appropriate team or remove from org
      3. Update access policy if the user should be retained

      ---
      *Generated by [access-reviewer](https://github.com/launchapp-dev/ao-example-access-reviewer)*
```

### Sample Compliance Report Output (`output/compliance-report.md`)
```markdown
# Access Review Compliance Report

**Organization:** launchapp-dev
**Review Date:** 2026-03-31
**Review Type:** Weekly Automated Review
**Review ID:** AR-2026-03-31-001

---

## Executive Summary

| Metric | Value |
|---|---|
| Total Users Reviewed | 47 |
| Total Repositories | 83 |
| Total Teams | 12 |
| Violations Found | 8 |
| Critical Violations | 1 |
| High Violations | 3 |
| Medium Violations | 4 |
| Compliance Score | 91.4% |

## Findings

| # | User | Repository | Violation | Severity | Remediation |
|---|---|---|---|---|---|
| 1 | former-dev | infrastructure | Direct admin (not in policy) | 🔴 Critical | Remove access immediately |
| 2 | contractor-x | billing-service | Write access (policy: read) | 🟠 High | Downgrade to read |
| 3 | old-intern | * (org member) | Inactive 120 days, write access | 🟠 High | Remove or downgrade |
| ... | ... | ... | ... | ... | ... |

## Trend

| Metric | This Week | Last Week | Delta |
|---|---|---|---|
| Compliance Score | 91.4% | 89.2% | +2.2% ↑ |
| Violations | 8 | 11 | -3 ↓ |
| Critical | 1 | 2 | -1 ↓ |

## Sign-Off

- [ ] Reviewed by Security Lead
- [ ] Remediation actions assigned
- [ ] Evidence archived for audit

---
*Generated by access-reviewer pipeline | Next review: 2026-04-07*
```

---

## Directory Structure

```
examples/access-reviewer/
├── .ao/workflows/
│   ├── agents.yaml
│   ├── phases.yaml
│   ├── workflows.yaml
│   ├── mcp-servers.yaml
│   └── schedules.yaml
├── config/
│   ├── org-config.yaml
│   ├── access-policy.yaml
│   └── issue-templates.yaml
├── scripts/
│   ├── extract-members.sh
│   ├── extract-permissions.sh
│   └── extract-drift.sh
├── data/
│   ├── raw/
│   │   ├── team-members/
│   │   ├── team-repos/
│   │   └── repo-collaborators/
│   ├── access-maps/
│   │   ├── by-user/
│   │   └── by-repo/
│   ├── violations/
│   │   └── by-severity/
│   ├── history/
│   └── issue-tracker.json
├── output/
│   ├── compliance-report.md
│   ├── executive-summary.md
│   ├── access-matrix.md
│   ├── remediation-tracker.md
│   └── drift-report.md
├── CLAUDE.md
└── README.md
```
