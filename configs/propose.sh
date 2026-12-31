#!/usr/bin/env bash
# propose.sh <proposal>: puts new data on a branch data/refresh-<number of the run>, for which
# ravaudeur opens the request within the hour, and keeps an issue about what a person has to look
# at. PATHS are the files it may change, RUN is the address of the run. The folder holds what a
# program made that read other people's data, so all of it is only text here:
#   proposal.json  {"changes": [the files it changed]}, empty when nothing is new
#   files/<file>   the new content of each
#   title, body.md the title of the request, and what is new
#   notices.json   if there is one: what changed elsewhere and has to be looked at by a
#                  person, a list of {title, body}, for some with two commits of a
#                  repository at GitHub: {upstream: owner/name, from, to}
set -euo pipefail
proposal=$1
fail() {
  echo "::error::$*"
  exit 1
}
# In code neither a name nor a number becomes a message or a link. LC_ALL: else the marks
# close before a byte that is no text.
# shellcheck disable=SC2016 # Markdown
code() { tr '\n\r`' "  '" | cut -c1-1500 | LC_ALL=C sed 's/^ *//; s/ *$//; s/.*/`&`/'; }

work=$(mktemp -d)
# A link could lead to the key of this job.
[ -z "$(find "$proposal" ! -type f ! -type d)" ] || fail 'The proposal holds something else than files and folders'
jq -r '.changes[]' "$proposal/proposal.json" >"$work/changes"
while read -r file; do
  grep -qxF -- "$file" <<<"$PATHS" || fail "The proposal changes $(code <<<"$file"), which is not one of the files it may change"
  [ -f "$proposal/files/$file" ] || fail "The proposal has no content for $file"
done <"$work/changes"

git fetch -q origin '+refs/heads/data/refresh-*:refs/remotes/origin/data/refresh-*'
earlier=$(git for-each-ref --format='%(refname:lstrip=3)' 'refs/remotes/origin/data/refresh-*' | grep -xE 'data/refresh-[0-9]+') || true
bot='41898282+github-actions[bot]@users.noreply.github.com'
branch=
if [ -s "$work/changes" ]; then
  # It becomes the title of the commit and of the request.
  title=$(cat "$proposal/title")
  [[ $title =~ ^[a-z]+(\([a-z0-9/-]+\))?:\ [A-Za-z0-9\ ,.:+_/-]{1,90}$ ]] || fail "The title $(code <<<"$title") has characters that have no place in one"
  while read -r file; do
    mkdir -p "$(dirname "$file")"
    cp "$proposal/files/$file" "$file"
    git add -- "$file"
  done <"$work/changes"
  # The same data may wait since the last time, or somebody has closed its request.
  mapfile -t mine < <(grep . <<<"$PATHS")
  for old in $earlier; do
    ! git diff --cached --quiet "origin/$old" -- "${mine[@]}" || branch=$old
  done
  if [ -z "$branch" ]; then
    branch=data/refresh-$GITHUB_RUN_NUMBER
    git switch -q -c "$branch"
    git -c user.name='github-actions[bot]' -c user.email="$bot" commit -q -m "$title" -m "Made by $RUN."
    git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push -q origin "$branch"
  fi
  # The request names the run, and the run says what is new.
  printf '%s: %s\n' "$branch" "$(code <"$proposal/body.md")" >>"$GITHUB_STEP_SUMMARY"
fi
if [ -f "$proposal/notices.json" ]; then
  jq -c '.[]' "$proposal/notices.json" | while read -r notice; do
    printf -- '- To look at: %s. %s%s\n' "$(jq -r .title <<<"$notice" | code)" "$(jq -r .body <<<"$notice" | code)" \
      "$(jq -r 'select(.from) | "\(.upstream)/compare/\(.from)...\(.to)" | select(test("^[\\w.-]+/[\\w.-]+/compare/[0-9a-f]{40}[.]{3}[0-9a-f]{40}$")) | " The change: https://github.com/\(.)"' <<<"$notice")"
  done >>"$work/lines"
fi
touch "$work/lines"
bash "$(dirname "$0")/issue.sh" 'New data from outside' "$work/lines" 'The program that renews the data met these, and only a person can judge them.'
# An older proposal is out of date, but for one that somebody worked on. Without its branch its
# request closes, and the new one takes its place.
for old in $earlier; do
  [ "$old" != "$branch" ] && [ "$(git log -1 --format=%ae "origin/$old")" = "$bot" ] || continue
  # Only as it was looked at: a commit that came since stays.
  git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push -q --force-with-lease="$old:$(git rev-parse "origin/$old")" origin ":refs/heads/$old"
done
