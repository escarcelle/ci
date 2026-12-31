#!/usr/bin/env bash
# apply.sh <repository>: brings the rules in this folder to a repository of
# escarcelle and takes away all others it has, such as those it brought along from
# another account. Makes dev the branch people see, and turns on CodeQL, which
# GitHub offers to public ones. Needs the right to change its settings. Can be run
# again.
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
while IFS=$'\t' read -r id name; do
  [ -n "$id" ] || continue
  jq -e -s --arg name "$name" 'any(.name == $name)' ./*.json >/dev/null || {
    gh api -X DELETE "repos/$repo/rulesets/$id"
    echo "removed $name"
  }
done <<<"$have"
gh api -X PATCH "repos/$repo" -f default_branch=dev -F allow_auto_merge=true -F delete_branch_on_merge=true \
  -F allow_squash_merge=true -F allow_merge_commit=false -F allow_rebase_merge=false \
  -f squash_merge_commit_title=PR_TITLE -f squash_merge_commit_message=PR_BODY --jq '"set up \(.full_name)"'
# Off since before the move, so that nothing ran under the old rules.
gh api -X PUT "repos/$repo/actions/permissions" -F enabled=true -f allowed_actions=all --silent
if [ "$(gh api "repos/$repo" --jq .visibility)" = public ]; then
  gh api -X PATCH "repos/$repo/code-scanning/default-setup" -f state=configured -f query_suite=extended --silent
  echo 'CodeQL is on'
fi
