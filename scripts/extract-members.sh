#!/usr/bin/env bash
# extract-members.sh — Extract org members, outside collaborators, and teams via GitHub API
# Writes to data/raw/ directory

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# Read org from config
ORG=$(grep '^org:' "$PROJECT_ROOT/config/org-config.yaml" | awk '{print $2}' | tr -d '"')
if [ -z "$ORG" ]; then
  echo "ERROR: Could not read org from config/org-config.yaml" >&2
  exit 1
fi

echo "Extracting members for org: $ORG"

# Create output directories
mkdir -p "$PROJECT_ROOT/data/raw/team-members"
mkdir -p "$PROJECT_ROOT/data/raw/team-repos"
mkdir -p "$PROJECT_ROOT/data/raw/repo-collaborators"

# ── Org members ──────────────────────────────────────────────────────────────
echo "Fetching org members..."
if gh api "orgs/$ORG/members" --paginate \
  --jq '[.[] | {login: .login, avatar_url: .avatar_url, site_admin: .site_admin}]' \
  2>/dev/null > "$PROJECT_ROOT/data/raw/org-members.json"; then
  COUNT=$(python3 -c "import json,sys; d=json.load(sys.stdin); print(len(d))" < "$PROJECT_ROOT/data/raw/org-members.json" 2>/dev/null || echo "?")
  echo "  ✓ $COUNT org members"
else
  echo "  WARN: Could not fetch org members, writing empty array" >&2
  echo "[]" > "$PROJECT_ROOT/data/raw/org-members.json"
fi

# ── Outside collaborators ────────────────────────────────────────────────────
echo "Fetching outside collaborators..."
if gh api "orgs/$ORG/outside_collaborators" --paginate \
  --jq '[.[] | {login: .login, avatar_url: .avatar_url}]' \
  2>/dev/null > "$PROJECT_ROOT/data/raw/outside-collaborators.json"; then
  COUNT=$(python3 -c "import json,sys; d=json.load(sys.stdin); print(len(d))" < "$PROJECT_ROOT/data/raw/outside-collaborators.json" 2>/dev/null || echo "?")
  echo "  ✓ $COUNT outside collaborators"
else
  echo "  WARN: Could not fetch outside collaborators, writing empty array" >&2
  echo "[]" > "$PROJECT_ROOT/data/raw/outside-collaborators.json"
fi

# ── Teams ────────────────────────────────────────────────────────────────────
echo "Fetching teams..."
if gh api "orgs/$ORG/teams" --paginate \
  --jq '[.[] | {id: .id, slug: .slug, name: .name, description: .description, permission: .permission, members_count: .members_count, repos_count: .repos_count}]' \
  2>/dev/null > "$PROJECT_ROOT/data/raw/teams.json"; then
  COUNT=$(python3 -c "import json,sys; d=json.load(sys.stdin); print(len(d))" < "$PROJECT_ROOT/data/raw/teams.json" 2>/dev/null || echo "?")
  echo "  ✓ $COUNT teams"
else
  echo "  WARN: Could not fetch teams, writing empty array" >&2
  echo "[]" > "$PROJECT_ROOT/data/raw/teams.json"
fi

echo ""
echo "extract-members.sh complete. Files written to data/raw/"
echo "  - org-members.json"
echo "  - outside-collaborators.json"
echo "  - teams.json"
