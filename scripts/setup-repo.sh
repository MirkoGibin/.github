#!/usr/bin/env bash
# Brings a GitHub repository in line with WAY_OF_WORKING.md (sections 3, 5, 6).
# Safe to run again: it creates or updates, never deletes.
#
#   scripts/setup-repo.sh [--prune-default-labels] OWNER/REPO [EXTRA_REQUIRED_CHECK ...]
#
# The text check "text-check / scan" is always required; pass the names of the
# repository's own CI checks as extra arguments, e.g. "test / test".
#
# --prune-default-labels deletes the labels GitHub creates in every new
# repository, which overlap with the way of working's own, but only those that
# no issue or pull request uses. It is the one thing this script deletes.
# The secret PRIVATE_PATTERNS is set separately (WAY_OF_WORKING.md, section 10).
set -euo pipefail

prune=false
if [[ ${1:-} == --prune-default-labels ]]; then
  prune=true
  shift
fi
if [[ $# -lt 1 || $1 != */* ]]; then
  echo "usage: $0 [--prune-default-labels] OWNER/REPO [EXTRA_REQUIRED_CHECK ...]" >&2
  exit 2
fi
repo=$1
shift
checks=("text-check / scan" "$@")

echo "== labels"
while IFS='|' read -r name color description; do
  gh label create "$name" -R "$repo" --color "$color" --description "$description" --force >/dev/null
  echo "  $name"
done <<'LABELS'
bug|d73a4a|The system does not behave as documented
change|a2eeef|New behaviour, an improvement or a removal
incident|b60205|A production failure that affected or could affect users
decision|5319e7|A choice to make before work can go on
chore|cfd3d7|Maintenance with no change in behaviour
needs-triage|fbca04|Not looked at yet
needs-info|fef2c0|Cannot go on without more evidence
verifying|0e8a16|Merged and released; waits for a check in real use
priority-high|e11d21|Next to be worked on; for incidents, now
priority-low|c5def5|Backlog
LABELS

if $prune; then
  echo "== GitHub default labels"
  existing=$(gh label list -R "$repo" --limit 200 --json name --jq '.[].name')
  for name in accessibility documentation duplicate enhancement "good first issue" "help wanted" invalid question wontfix; do
    grep -qxF "$name" <<<"$existing" || continue
    used=$(( $(gh issue list -R "$repo" --state all --label "$name" --limit 1 --json number --jq length) \
           + $(gh pr list -R "$repo" --state all --label "$name" --limit 1 --json number --jq length) ))
    if (( used > 0 )); then
      echo "  kept: $name (still used by an issue or pull request)"
    else
      gh label delete "$name" -R "$repo" --yes >/dev/null
      echo "  deleted: $name"
    fi
  done
fi

echo "== merge settings"
gh api -X PATCH "repos/$repo" \
  -F allow_squash_merge=true -F allow_merge_commit=false -F allow_rebase_merge=false \
  -F delete_branch_on_merge=true -F allow_auto_merge=true \
  -f squash_merge_commit_title=PR_TITLE -f squash_merge_commit_message=PR_BODY >/dev/null
echo "  squash only, PR title as commit message, merged branches deleted, auto-merge allowed"

echo "== ruleset 'default-branch'"
required=$(printf '%s\n' "${checks[@]}" | python3 -c 'import json,sys; print(json.dumps([{"context": l.strip()} for l in sys.stdin if l.strip()]))')
body=$(python3 - "$required" <<'PY'
import json, sys
print(json.dumps({
  "name": "default-branch",
  "target": "branch",
  "enforcement": "active",
  "bypass_actors": [],
  "conditions": {"ref_name": {"include": ["~DEFAULT_BRANCH"], "exclude": []}},
  "rules": [
    {"type": "deletion"},
    {"type": "non_fast_forward"},
    {"type": "pull_request", "parameters": {
      "required_approving_review_count": 0,
      "dismiss_stale_reviews_on_push": False,
      "require_code_owner_review": False,
      "require_last_push_approval": False,
      "required_review_thread_resolution": False,
      "allowed_merge_methods": ["squash"]}},
    {"type": "required_status_checks", "parameters": {
      "strict_required_status_checks_policy": False,
      "required_status_checks": json.loads(sys.argv[1])}},
  ],
}))
PY
)
id=$(gh api "repos/$repo/rulesets" --jq '.[] | select(.name == "default-branch") | .id')
if [[ -n $id ]]; then
  printf '%s' "$body" | gh api -X PUT "repos/$repo/rulesets/$id" --input - >/dev/null
  echo "  updated"
else
  printf '%s' "$body" | gh api -X POST "repos/$repo/rulesets" --input - >/dev/null
  echo "  created"
fi
echo "  required checks: ${checks[*]}"

if ! gh secret list -R "$repo" --json name --jq '.[].name' | grep -qx PRIVATE_PATTERNS; then
  echo "!! secret PRIVATE_PATTERNS is not set: the text check will fail until it is (WAY_OF_WORKING.md, section 10)"
fi
