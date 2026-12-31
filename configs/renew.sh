#!/usr/bin/env bash
# renew.sh <folder> <all is known>: reads what the night found in each image, one folder
# image-<name>-<machine> for each. It keeps an issue about the serious holes that a new build
# does not close, and orders one new build for an image that wants one.
set -euo pipefail
known=$2
title='Serious holes in the image that a new build does not close'
work=$(mktemp -d)
cd "$1"

tell() {
  local open new
  gh issue list --author 'github-actions[bot]' --state open --limit 1000 --json number,title,body \
    | jq --arg title "$title" 'map(select(.title == $title))[0] // {}' >"$work/issue"
  open=$(jq -r '.number // empty' "$work/issue")
  jq -r '.body // ""' "$work/issue" | tr -d '\r' | sed -n '/^- \[/p' >"$work/before"
  {
    # What nobody could look at this time stays as it was.
    [ "$known" = true ] || cat "$work/before"
    find . -path './image-*/stay' | while read -r file; do
      name=${file#./image-} name=${name%/stay}
      awk -v name="${name%-*}" -v machine="${name##*-}" \
        '{ printf "- [%s](https://osv.dev/vulnerability/%s) in `%s`, in `:%s` for %s\n", $1, $1, $2, name, machine }' "$file"
    done
  } | LC_ALL=C sort -u >"$work/stay"
  if [ ! -s "$work/stay" ]; then
    [ -z "$open" ] || gh issue close "$open" --comment "None is left: $RUN"
    return
  fi
  {
    cat "$work/stay"
    printf '\nEach has a repair, but a new build does not bring it, because the part is fixed to a version or comes inside something else, such as a program from another image. Raise it, or wait for whoever ships it. This closes by itself. Found by %s.\n' "$RUN"
  } >"$work/body"
  if [ -z "$open" ]; then
    gh issue create --title "$title" --assignee cplieger --body-file "$work/body"
    return
  fi
  # A changed text sends no message, a comment does.
  new=$(LC_ALL=C comm -13 <(LC_ALL=C sort -u "$work/before") "$work/stay")
  [ -z "$new" ] || gh issue comment "$open" --body "New:"$'\n\n'"$new"
  gh issue edit "$open" --body-file "$work/body"
}
tell

for name in dev latest; do
  find . -path "./image-$name-*/branch" -exec cat {} + | sort -u | sed -nE '/^(dev|release\/[0-9]+\.[0-9]+)$/p' >"$work/branch"
  while read -r branch; do gh workflow run release.yaml --ref "$branch" -f rebuild=true; done <"$work/branch"
done
