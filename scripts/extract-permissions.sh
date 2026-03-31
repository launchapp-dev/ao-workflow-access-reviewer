#!/usr/bin/env bash
# extract-permissions.sh — Extract team memberships, team repo access, and direct repo collaborators
# Reads data/raw/teams.json and fetches per-team and per-repo detail
# Writes to data/raw/team-members/, data/raw/team-repos/, data/raw/repo-collaborators/

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

ORG=$(grep '^org:' "$PROJECT_ROOT/config/org-config.yaml" | awk '{print $2}' | tr -d '"')
DELAY_MS=$(grep 'rate_limit_delay_ms:' "$PROJECT_ROOT/config/org-config.yaml" | awk '{print $2}' || echo "500")
DELAY_SEC=$(echo "scale=3; $DELAY_MS / 1000" | bc)

echo "Extracting permissions for org: $ORG (rate limit delay: ${DELAY_MS}ms)"

mkdir -p "$PROJECT_ROOT/data/raw/team-members"
mkdir -p "$PROJECT_ROOT/data/raw/team-repos"
mkdir -p "$PROJECT_ROOT/data/raw/repo-collaborators"

# ── Per-team: members and repo access ────────────────────────────────────────
TEAMS_FILE="$PROJECT_ROOT/data/raw/teams.json"
if [ ! -f "$TEAMS_FILE" ]; then
  echo "ERROR: data/raw/teams.json not found. Run extract-members.sh first." >&2
  exit 1
fi

TEAM_SLUGS=$(python3 -c "
import json, sys
teams = json.load(sys.stdin)
for t in teams:
    print(t['slug'])
" < "$TEAMS_FILE")

TEAM_COUNT=$(echo "$TEAM_SLUGS" | grep -c . || echo 0)
echo "Processing $TEAM_COUNT teams..."

for SLUG in $TEAM_SLUGS; do
  OUT_MEMBERS="$PROJECT_ROOT/data/raw/team-members/$SLUG.json"
  OUT_REPOS="$PROJECT_ROOT/data/raw/team-repos/$SLUG.json"

  # Team members
  if gh api "orgs/$ORG/teams/$SLUG/members" --paginate \
    --jq '[.[] | {login: .login, role: "member"}]' \
    2>/dev/null > "$OUT_MEMBERS"; then
    COUNT=$(python3 -c "import json,sys; d=json.load(sys.stdin); print(len(d))" < "$OUT_MEMBERS" 2>/dev/null || echo "?")
    echo "  ✓ team/$SLUG members: $COUNT"
  else
    echo "  WARN: Could not fetch members for team $SLUG" >&2
    echo "[]" > "$OUT_MEMBERS"
  fi
  sleep "$DELAY_SEC"

  # Team maintainers (separate call, then merge)
  MAINTAINERS_TMP=$(mktemp)
  if gh api "orgs/$ORG/teams/$SLUG/members?role=maintainer" --paginate \
    --jq '[.[] | {login: .login, role: "maintainer"}]' \
    2>/dev/null > "$MAINTAINERS_TMP"; then
    # Merge members + maintainers, maintainers override members
    python3 -c "
import json, sys
with open('$OUT_MEMBERS') as f: members = json.load(f)
with open('$MAINTAINERS_TMP') as f: maintainers = json.load(f)
maintainer_logins = {m['login'] for m in maintainers}
merged = [m for m in members if m['login'] not in maintainer_logins] + maintainers
with open('$OUT_MEMBERS', 'w') as f: json.dump(merged, f, indent=2)
"
  fi
  rm -f "$MAINTAINERS_TMP"
  sleep "$DELAY_SEC"

  # Team repos
  if gh api "orgs/$ORG/teams/$SLUG/repos" --paginate \
    --jq '[.[] | {name: .name, full_name: .full_name, private: .private, permissions: .permissions}]' \
    2>/dev/null > "$OUT_REPOS"; then
    COUNT=$(python3 -c "import json,sys; d=json.load(sys.stdin); print(len(d))" < "$OUT_REPOS" 2>/dev/null || echo "?")
    echo "  ✓ team/$SLUG repos: $COUNT"
  else
    echo "  WARN: Could not fetch repos for team $SLUG" >&2
    echo "[]" > "$OUT_REPOS"
  fi
  sleep "$DELAY_SEC"
done

# ── Per-repo: direct collaborators ───────────────────────────────────────────
# Collect all unique repos from team-repos files
echo ""
echo "Collecting unique repos from team assignments..."
ALL_REPOS=$(python3 -c "
import json, os, glob
repos = set()
for f in glob.glob('$PROJECT_ROOT/data/raw/team-repos/*.json'):
    try:
        data = json.load(open(f))
        for r in data:
            repos.add(r['name'])
    except:
        pass
for r in sorted(repos):
    print(r)
")

REPO_COUNT=$(echo "$ALL_REPOS" | grep -c . || echo 0)
echo "Fetching direct collaborators for $REPO_COUNT repos..."

for REPO in $ALL_REPOS; do
  OUT_COLLABS="$PROJECT_ROOT/data/raw/repo-collaborators/$REPO.json"

  if gh api "repos/$ORG/$REPO/collaborators" --paginate \
    --jq '[.[] | {login: .login, role_name: .role_name, permissions: .permissions}]' \
    2>/dev/null > "$OUT_COLLABS"; then
    COUNT=$(python3 -c "import json,sys; d=json.load(sys.stdin); print(len(d))" < "$OUT_COLLABS" 2>/dev/null || echo "?")
    echo "  ✓ $REPO collaborators: $COUNT"
  else
    echo "  WARN: Could not fetch collaborators for $REPO" >&2
    echo "[]" > "$OUT_COLLABS"
  fi
  sleep "$DELAY_SEC"
done

echo ""
echo "extract-permissions.sh complete."
echo "  - team-members/: $(ls "$PROJECT_ROOT/data/raw/team-members/" | wc -l | tr -d ' ') files"
echo "  - team-repos/: $(ls "$PROJECT_ROOT/data/raw/team-repos/" | wc -l | tr -d ' ') files"
echo "  - repo-collaborators/: $(ls "$PROJECT_ROOT/data/raw/repo-collaborators/" | wc -l | tr -d ' ') files"
