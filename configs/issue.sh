#!/usr/bin/env bash
# issue.sh <title> <file> <note> [<all is known>]: keeps one open issue with the lines of the
# file, which each begin with "- ". Without a line it is closed. A new line is a comment too,
# because a changed text sends nobody a message. RUN is the address of the run.
set -euo pipefail
title=$1 note=$3 known=${4:-true}
work=$(mktemp -d)
gh issue list --author 'github-actions[bot]' --state open --limit 1000 --json number,title,body \
  | jq --arg title "$title" 'map(select(.title == $title))[0] // {}' >"$work/issue"
open=$(jq -r '.number // empty' "$work/issue")
jq -r '.body // ""' "$work/issue" | tr -d '\r' | sed -n '/^- /p' | LC_ALL=C sort -u >"$work/before"
# What nobody could look at this time stays as it was.
if [ "$known" = true ]; then cat "$2"; else cat "$2" "$work/before"; fi | LC_ALL=C sort -u >"$work/now"
if [ ! -s "$work/now" ]; then
  [ -z "$open" ] || gh issue close "$open" --comment "None is left: $RUN"
  exit 0
fi
{
  cat "$work/now"
  printf '\n%s This closes by itself. Found by %s.\n' "$note" "$RUN"
} >"$work/body"
if [ -z "$open" ]; then
  gh issue create --title "$title" --assignee cplieger --body-file "$work/body"
  exit 0
fi
new=$(LC_ALL=C comm -13 "$work/before" "$work/now")
[ -z "$new" ] || gh issue comment "$open" --body "New:"$'\n\n'"$new"
gh issue edit "$open" --body-file "$work/body"
