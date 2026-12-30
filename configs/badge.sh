#!/usr/bin/env bash
# badge.sh <file> <label> <text> <colour>: writes one badge for shields.io to the branch
# `badges` of GH_REPO, beside the others there. The README of a repository shows it.
set -euo pipefail

file=$1
json=$(jq -nc --arg label "$2" --arg message "$3" --arg color "$4" '{schemaVersion: 1, $label, $message, $color}')
repo='repos/{owner}/{repo}'

write() {
  local branch commit old tree
  branch=$(gh api "$repo/git/matching-refs/heads/badges" --jq '.[] | select(.ref == "refs/heads/badges") | .ref') || return
  if [ -z "$branch" ]; then
    # Its first commit has no parent, so the branch holds the badges alone.
    tree=$(jq -n --arg path "$file" --arg content "$json" '{tree: [{$path, mode: "100644", type: "blob", $content}]}' | gh api "$repo/git/trees" --input - --jq .sha) \
      && commit=$(gh api "$repo/git/commits" -f message="chore: $file" -f tree="$tree" --jq .sha) \
      && gh api "$repo/git/refs" -f ref=refs/heads/badges -f sha="$commit" --jq .ref
    return
  fi
  old=$(gh api "$repo/contents?ref=badges" --jq ".[] | select(.name == \"$file\") | .sha") || return
  [ "$old" != "$(printf %s "$json" | git hash-object --stdin)" ] || return 0
  gh api -X PUT "$repo/contents/$file" -f branch=badges -f message="chore: $file" -f content="$(printf %s "$json" | base64 -w0)" ${old:+-f "sha=$old"} --jq .commit.sha
}

# Somebody else may write a badge at the same moment.
for _ in 1 2 3; do
  ! write || exit 0
  sleep 5
done
exit 1
