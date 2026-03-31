# Access Reviewer — Agent Context

This is an automated identity access review pipeline for GitHub organizations.

## What This Repo Does

Runs weekly (and on-demand) to:
1. Extract current GitHub org permissions via `gh api` command phases
2. Compare against `config/access-policy.yaml` to find violations
3. Classify violations by severity (critical/high/medium/low)
4. Generate compliance reports for SOC 2 / ISO 27001 evidence
5. Create GitHub issues for remediation of critical and high violations

## Data Flow

```
gh API → data/raw/ → data/access-maps/ → data/violations/ → output/
                                        ↕
                                  memory MCP (baseline)
```

## Key Config Files

- `config/org-config.yaml` — Set the org name and sensitive repo list here
- `config/access-policy.yaml` — Define who SHOULD have access to what
- `config/issue-templates.yaml` — GitHub issue templates per violation type

## Violation Types

| Type | What It Means |
|---|---|
| `over_privileged` | User has higher permission than policy allows |
| `stale_access` | User hasn't been active in >90 days but still has write/admin |
| `orphaned_account` | Org member with no team and not in policy |
| `outside_collab_violation` | Outside collaborator not listed in policy |
| `direct_admin` | Admin access granted directly instead of via team |
| `policy_drift` | Permission changed since last baseline snapshot |

## Severity → Action

| Severity | Action |
|---|---|
| Critical | Immediate remediation + GitHub issue created |
| High | Next sprint remediation + GitHub issue created |
| Medium | Scheduled remediation (issue created if >5 of same type) |
| Low | Tracked in compliance report only, no issue created |

## Workflows

- `access-review` — Full review: extract → normalize → compare → classify → report → triage → create issues
- `drift-check` — Lightweight: extract members only → compare against memory baseline → drift report

## Memory MCP Usage

`policy-comparator` and `compliance-reporter` both access memory MCP entity `access-baseline-latest`.
This stores the previous review's access snapshot for drift detection and trend reporting.
On the first ever run, no baseline will exist — the pipeline handles this gracefully.

## Output Documents

All output goes to `output/`:
- `compliance-report.md` — Full formal audit trail (SOC 2 / ISO 27001 evidence)
- `executive-summary.md` — One-page summary for leadership
- `access-matrix.md` — User×repo permission matrix
- `remediation-tracker.md` — Prioritized remediation list
- `drift-report.md` — Written by drift-check workflow

## Issue Deduplication

`data/issue-tracker.json` tracks all created issues. Before creating a new issue,
`remediation-writer` checks this file for an existing issue with the same `violation_key`
(format: `user:repo:violation_type`). Duplicates are skipped.

## Environment Variables

- `GITHUB_TOKEN` — Required. GitHub PAT with `read:org` and `repo` scopes.
