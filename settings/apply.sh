#!/usr/bin/env bash
# apply.sh <repository>: brings the rules in this folder to a repository of
# escarcelle and takes away all others it has, such as those it brought along from
# another account. Makes dev the branch people see, and turns on the searches
# GitHub offers to public repositories, with private reports of holes. Needs the
# right to change its settings. Can be run again.
set -euo pipefail
cd "$(dirname "$0")"
repo="escarcelle/$1"
files=()
for file in ./*.json; do
  # It numbers each change of its templates by itself, with a program of its own.
  [ "$1 $file" = 'unraid-templates ./stable-versions.json' ] || files+=("$file")
done
ours=$(jq -r .name "${files[@]}")
have=$(gh api "repos/$repo/rulesets?includes_parents=false" --jq '.[] | "\(.id)\t\(.name)"')
for file in "${files[@]}"; do
  name=$(jq -r .name "$file")
  id=$(awk -F'\t' -v n="$name" '$2 == n { print $1 }' <<<"$have")
  if [ -n "$id" ]; then
    gh api -X PUT "repos/$repo/rulesets/$id" --input "$file" --jq '"changed \(.name)"'
  else
    gh api -X POST "repos/$repo/rulesets" --input "$file" --jq '"added \(.name)"'
  fi
done
while IFS=$'\t' read -r id name; do
  if [ -z "$id" ] || grep -Fxq -- "$name" <<<"$ours"; then continue; fi
  gh api -X DELETE "repos/$repo/rulesets/$id"
  echo "removed $name"
done <<<"$have"
for old in dev main; do
  # From before there were rules. GitHub says 404 where there is none.
  gh api -X DELETE "repos/$repo/branches/$old/protection" --silent 2>/dev/null && echo "removed the old protection of $old" || true
done
branch=$(gh api "repos/$repo/git/matching-refs/heads/dev" --jq '.[] | select(.ref == "refs/heads/dev") | "dev"')
gh api -X PATCH "repos/$repo" ${branch:+-f "default_branch=$branch"} -F allow_auto_merge=true -F delete_branch_on_merge=true \
  -F allow_squash_merge=true -F allow_merge_commit=false -F allow_rebase_merge=false \
  -F has_issues=true -F has_wiki=false -F has_projects=false -F has_discussions=false -F allow_update_branch=false -F web_commit_signoff_required=false \
  -f squash_merge_commit_title=PR_TITLE -f squash_merge_commit_message=PR_BODY --jq '"set up \(.full_name)"'
if [ "$(gh api "repos/$repo" --jq .visibility)" = public ]; then
  gh api -X PUT "repos/$repo/vulnerability-alerts" # with the dependency graph, which dependency review reads
  gh api -X PUT "repos/$repo/private-vulnerability-reporting"
  gh api -X PATCH "repos/$repo" --silent --input - <<'JSON'
{"security_and_analysis": {"secret_scanning": {"status": "enabled"}, "secret_scanning_push_protection": {"status": "enabled"}, "dependabot_security_updates": {"status": "disabled"}}}
JSON
fi
# Off since before the move, so that nothing ran under the old rules.
gh api -X PUT "repos/$repo/actions/permissions" -F enabled=true --silent
if [ "$(gh api "repos/$repo" --jq .visibility)" = public ]; then
  # Last, because GitHub refuses it while it is still being set up.
  gh api -X PATCH "repos/$repo/code-scanning/default-setup" -f state=configured -f query_suite=extended --silent
  echo "GitHub's own searches are on"
fi
