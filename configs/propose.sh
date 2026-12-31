#!/usr/bin/env bash
# propose.sh <proposal>: puts new data on a branch data/refresh-<number of the run> and keeps
# an issue that says how to open the request. PATHS are the files it may change, RUN is the
# address of the run. The folder holds what a program made that read other people's data, so
# all of it is only text here:
#   proposal.json  {"changes": [the files it changed]}, empty when nothing is new
#   files/<file>   the new content of each
#   title, body.md the title and the text of the request
#   notices.json   if there is one: what changed elsewhere and has to be looked at by a
#                  person, a list of {title, body} with {upstream, from, to} for some
set -euo pipefail
proposal=$1
fail() {
  echo "::error::$*"
  exit 1
}
# shellcheck disable=SC2016 # Markdown. In `code` neither a name nor a number becomes a message or a link.
code() { tr '\n\r`' "  '" | cut -c1-1500 | sed 's/^ *//; s/ *$//; s/.*/`&`/'; }

work=$(mktemp -d)
jq -r '.changes[]' "$proposal/proposal.json" >"$work/changes"
while read -r file; do
  grep -qxF -- "$file" <<<"$PATHS" || fail "The proposal changes $(code <<<"$file"), which is not one of the files it may change"
  [ -f "$proposal/files/$file" ] || fail "The proposal has no content for $file"
done <"$work/changes"

git fetch -q origin '+refs/heads/data/refresh-*:refs/remotes/origin/data/refresh-*'
branch=
if [ -s "$work/changes" ]; then
  # Somebody copies it into a shell with the command of the issue.
  title=$(cat "$proposal/title")
  [[ $title =~ ^[a-z]+(\([a-z0-9/-]+\))?:\ [A-Za-z0-9\ ,.:+_/-]{1,90}$ ]] || fail "The title $(code <<<"$title") has characters that have no place in one"
  while read -r file; do
    mkdir -p "$(dirname "$file")"
    cp "$proposal/files/$file" "$file"
    git add -- "$file"
  done <"$work/changes"
  # The same proposal may wait since the last time.
  for old in $(git for-each-ref --format='%(refname:lstrip=3)' 'refs/remotes/origin/data/refresh-*'); do
    [ "$(git rev-parse "origin/$old^{tree}")" != "$(git write-tree)" ] || branch=$old
  done
  if [ -z "$branch" ]; then
    branch=data/refresh-$GITHUB_RUN_NUMBER
    # A character without width behind @ and #, so that the text names nobody and closes nothing.
    { printf '%s\n\n' "$title" && cat "$proposal/body.md"; } | sed 's/[@#]/&\xe2\x80\x8b/g' >"$work/message"
    git switch -q -c "$branch"
    git -c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' commit -q -F "$work/message"
    git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push -q origin "$branch"
  fi
  slug=$GITHUB_REPOSITORY
  # shellcheck disable=SC2016 # Markdown, and a command for somebody else's shell
  printf -- '- New data: `%s`, [see what changes](%s/%s/compare/%s...%s). This opens the request: `gh pr create -R %s --base %s --head %s --title "%s" --body "$(gh api repos/%s/commits/%s --jq ".commit.message | sub(\"[^\\n]*\\n*\"; \"\")")"`\n' \
    "$title" "$GITHUB_SERVER_URL" "$slug" "$GITHUB_REF_NAME" "$branch" "$slug" "$GITHUB_REF_NAME" "$branch" "$title" "$slug" "$branch" >>"$work/lines"
fi
# An older proposal that nobody opened is out of date.
for old in $(git for-each-ref --format='%(refname:lstrip=3)' 'refs/remotes/origin/data/refresh-*'); do
  [ "$old" != "$branch" ] || continue
  [ "$(gh pr list --head "$old" --state open --json number --jq length)" != 0 ] || gh api -X DELETE "repos/{owner}/{repo}/git/refs/heads/$old"
done
if [ -f "$proposal/notices.json" ]; then
  jq -c '.[]' "$proposal/notices.json" | while read -r notice; do
    printf -- '- To look at: %s. %s\n' "$(jq -r .title <<<"$notice" | code)" \
      "$(jq -r 'if .from then "(\(.upstream), \(.from)...\(.to)) " else "" end + .body' <<<"$notice" | code)"
  done >>"$work/lines"
fi
touch "$work/lines"
bash "$(dirname "$0")/issue.sh" 'New data from outside' "$work/lines" 'Nobody but a person can open a request here.'
