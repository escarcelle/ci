#!/usr/bin/env bash
# apply.sh <repository>: brings the rules in this folder to a repository of
# escarcelle, and turns on the searches GitHub offers to public ones. Needs the
# right to change its settings. Can be run again.
set -euo pipefail
cd "$(dirname "$0")"
repo="escarcelle/$1"
have=$(gh api "repos/$repo/rulesets" --jq '.[] | "\(.id)\t\(.name)"')
for file in *.json; do
  name=$(jq -r .name "$file")
  id=$(awk -F'\t' -v n="$name" '$2 == n { print $1 }' <<<"$have")
  if [ -n "$id" ]; then
    gh api -X PUT "repos/$repo/rulesets/$id" --input "$file" --jq '"changed \(.name)"'
  else
    gh api -X POST "repos/$repo/rulesets" --input "$file" --jq '"added \(.name)"'
  fi
done
gh api -X PATCH "repos/$repo" -F allow_auto_merge=true -F delete_branch_on_merge=true \
  -F allow_squash_merge=true -F allow_merge_commit=false -F allow_rebase_merge=false \
  -f squash_merge_commit_title=PR_TITLE -f squash_merge_commit_message=PR_BODY --jq '"set up \(.full_name)"'
if [ "$(gh api "repos/$repo" --jq .visibility)" = public ]; then
  gh api -X PATCH "repos/$repo/code-scanning/default-setup" -f state=configured -f query_suite=extended --silent
  gh api -X PUT "repos/$repo/vulnerability-alerts" # with the dependency graph, which dependency review reads
  gh api -X PATCH "repos/$repo" --silent --input - <<'JSON'
{"security_and_analysis": {"secret_scanning": {"status": "enabled"}, "secret_scanning_push_protection": {"status": "enabled"}}}
JSON
  echo "GitHub's own searches are on"
fi
