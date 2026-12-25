#!/usr/bin/env bash
# apply.sh <repository>: brings the rules in this folder to a repository of
# escarcelle. Needs the right to change its settings. Can be run again.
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
gh api -X PUT "repos/$repo/immutable-releases" --silent
