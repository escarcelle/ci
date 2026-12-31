#!/usr/bin/env bash
# renew.sh <folder> <all is known>: reads what the night found in each image, one folder
# image-<name>-<machine> for each. It orders one new build for an image that wants one, and keeps
# an issue about the serious holes that a new build does not close.
set -euo pipefail
known=$2
title='Serious holes in the image that a new build does not close'
work=$(mktemp -d)
touch "$work/stay"
cd "$1"

for name in dev latest; do
  branches=$(find . -path "./image-$name-*/branch" -exec cat {} + | sort -u)
  for branch in $branches; do gh workflow run release.yaml --ref "$branch" -f rebuild=true; done
done

find . -path './image-*/stay' | LC_ALL=C sort | while read -r file; do
  name=${file#./image-} name=${name%/stay}
  awk -v name="${name%-*}" -v machine="${name##*-}" \
    '{ printf "- [%s](https://osv.dev/vulnerability/%s) in `%s`, in `:%s` for %s\n", $1, $1, $2, name, machine }' "$file"
done >"$work/stay"

gh issue list --author 'github-actions[bot]' --state open --limit 1000 --json number,title,body \
  | jq --arg title "$title" 'map(select(.title == $title))[0] // {}' >"$work/issue"
open=$(jq -r '.number // empty' "$work/issue")
if [ ! -s "$work/stay" ]; then
  # A part of the night that broke off may have found some.
  if [ -n "$open" ] && [ "$known" = true ]; then gh issue close "$open" --comment "None is left: $RUN"; fi
  exit 0
fi
{
  cat "$work/stay"
  printf '\nEach has a repair, but a new build does not bring it, because the part is fixed to a version or comes inside something else, such as a program from another image. Raise it, or wait for whoever ships it. This closes by itself. Found by %s.\n' "$RUN"
} >"$work/body"
if [ -z "$open" ]; then
  gh issue create --title "$title" --assignee cplieger --body-file "$work/body"
  exit 0
fi
gh issue edit "$open" --body-file "$work/body"
# A changed text sends no message, a comment does.
new=$(grep -vxFf <(jq -r .body "$work/issue" | tr -d '\r') "$work/stay") || exit 0
gh issue comment "$open" --body "New:"$'\n\n'"$new"
