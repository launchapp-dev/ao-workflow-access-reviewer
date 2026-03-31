#!/usr/bin/env bash
# extract-drift.sh — Lightweight extraction for mid-cycle drift checks
# Only fetches org members and team memberships (skips per-repo collaborators)
# Used by the drift-check workflow

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

ORG=$(grep '^org:' "$PROJECT_ROOT/config/org-config.yaml" | awk '{print $2}' | tr -d '"')
DELAY_MS=$(grep 'rate_limit_delay_ms:' "$PROJECT_ROOT/config/org-config.yaml" | awk '{print $2}' || echo "500")
DELAY_SEC=$(echo "scale=3; $DELAY_MS / 1000" | bc)

echo "Drift extraction for org: $ORG"

mkdir -p "$PROJECT_ROOT/data/raw/team-members"

# ── Org members (same as full extraction) ────────────────────────────────────
echo "Fetching org members..."
if gh api "orgs/$ORG/members" --paginate \
  --jq '[.[] | {login: .login, site_admin: .site_admin}]' \
  2>/dev/null > "$PROJECT_ROOT/data/raw/org-members.json"; then
  COUNT=$(python3 -c "import json,sys; d=json.load(sys.stdin); print(len(d))" < "$PROJECT_ROOT/data/raw/org-members.json" 2>/dev/null || echo "?")
  echo "  ✓ $COUNT org members"
else
  echo "  WARN: Could not fetch org members" >&2
  echo "[]" > "$PROJECT_ROOT/data/raw/org-members.json"
fi

# ── Outside collaborators ────────────────────────────────────────────────────
echo "Fetching outside collaborators..."
if gh api "orgs/$ORG/outside_collaborators" --paginate \
  --jq '[.[] | {login: .login}]' \
  2>/dev/null > "$PROJECT_ROOT/data/raw/outside-collaborators.json"; then
  COUNT=$(python3 -c "import json,sys; d=json.load(sys.stdin); print(len(d))" < "$PROJECT_ROOT/data/raw/outside-collaborators.json" 2>/dev/null || echo "?")
  echo "  ✓ $COUNT outside collaborators"
else
  echo "  WARN: Could not fetch outside collaborators" >&2
  echo "[]" > "$PROJECT_ROOT/data/raw/outside-collaborators.json"
fi

# ── Teams ────────────────────────────────────────────────────────────────────
echo "Fetching teams..."
if gh api "orgs/$ORG/teams" --paginate \
  --jq '[.[] | {slug: .slug, name: .name, members_count: .members_count}]' \
  2>/dev/null > "$PROJECT_ROOT/data/raw/teams.json"; then
  TEAM_SLUGS=$(python3 -c "import json,sys; d=json.load(sys.stdin); [print(t['slug']) for t in d]" < "$PROJECT_ROOT/data/raw/teams.json" 2>/dev/null)
  sleep "$DELAY_SEC"

  # Team members only (skip repos for drift check)
  for SLUG in $TEAM_SLUGS; do
    if gh api "orgs/$ORG/teams/$SLUG/members" --paginate \
      --jq '[.[] | {login: .login, role: "member"}]' \
      2>/dev/null > "$PROJECT_ROOT/data/raw/team-members/$SLUG.json"; then
      true
    else
      echo "[]" > "$PROJECT_ROOT/data/raw/team-members/$SLUG.json"
    fi
    sleep "$DELAY_SEC"
  done

  TEAM_COUNT=$(echo "$TEAM_SLUGS" | grep -c . || echo 0)
  echo "  ✓ $TEAM_COUNT teams with membership data"
else
  echo "  WARN: Could not fetch teams" >&2
  echo "[]" > "$PROJECT_ROOT/data/raw/teams.json"
fi

echo ""
echo "extract-drift.sh complete (lightweight — members + team memberships only)"
