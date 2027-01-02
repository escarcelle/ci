#!/usr/bin/env bash
# mutants.sh <folder>: writes what the mutation tests found into one issue and a badge.
# The folder holds a report of gremlins for each Go module, with its `dir` added and the
# `text` of each change's lines and the one above them, or what `stryker.sh report` made of each
# web package. RUN is the page of this run. The issue closes when nothing is left to say.
# TITLE and BADGE are other words for them.
#
# An issue that somebody closed as not planned settles all places in it (settled.py), and the
# next look names other places only. What was cut off, or came before the end of a round, was
# not there to be looked at.
set -euo pipefail

title=${TITLE:-Changes that no test notices}
found=$(mktemp -d)
find "$1" -name '*.json' -exec cat {} + | jq -s . >"$found/all"
early='This is not all yet: it takes several nights, and the next one goes on.'
gh api --paginate -X GET "repos/$GITHUB_REPOSITORY/issues" -f state=closed -f creator='github-actions[bot]' -F per_page=100 \
  --jq ".[] | select(.title == \"$title\" and .state_reason == \"not_planned\").body | select(contains(\"$early\") | not)" >"$found/closed"
python3 -I "$(dirname "$0")/settled.py" "$found/all" "$found/closed" >"$found/settled"
jq -r --arg at "$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/blob" --arg commit "$GITHUB_SHA" --arg early "$early" '
  def code: gsub("\\s+"; " ") | sub("^ "; "") | gsub("`(?=`)"; "` ") | if length > 160 then .[:160] + " …" else . end | "`` \(.) ``";
  [.[] | .dir as $dir | (.commit // $commit) as $commit | .files[].mutations[] | {$commit, file: (if $dir == "." then "" else "\($dir)/" end + (.id | split(":")[0]))} + .] as $all
  | ($all | map(select(.status | IN("LIVED", "FLAKY", "NOT COVERED"))) | sort_by(.file, .line, .column)) as $missed
  | ($all | map(select(.status | IN("TIMED OUT", "RUN TIMED OUT", "ERRORED"))) | length) as $unknown
  | ($all | map(select(.status == "KILLED")) | length) as $noticed
  | "One small thing at a time was changed in the program, and its tests ran each time. They noticed \($noticed) of \($noticed + ($missed | length)) changes. A mistake in one of the places below would not be noticed either.",
    if any(.[]; .more) then "\n\($early)" else empty end,
    (.[] | select(.below) | "\nThe tests in \(.dir) notice less than its own settings ask for."),
    ($missed | group_by(.file)[] | "\n### \(.[0].file)\n",
      (.[] | "- [Line \(.line), column \(.column)](\($at)/\(.commit)/\(.file)#L\(.line)), \(.kind // (.type | ascii_downcase | gsub("_"; "-")))\({FLAKY: ", noticed only sometimes", "NOT COVERED": ", where no test runs"}[.status] // "")" + if .mutated then ": \(.mutated | code) in place of \(.original | code)" else "" end + " `\(.place)`")),
    if $unknown > 0 then "\n\($unknown) more gave no answer, because the program then ran without an end or took all the memory." else empty end' "$found/all" >"$found/list"
cat "$found/settled" >>"$found/list"

# An issue holds 65,536 characters.
LC_ALL=C awk '(n += length + 1) > 60000 { print "\nThe list goes on, but an issue holds no more. All of it is in the reports of the run."; exit } 1' "$found/list" >"$found/body"
more=$(jq 'any(.[]; .more)' "$found/all")
[ "$more" = true ] && settle= || settle=' When all that is left makes no difference, say why and close this issue as not planned: the next look then names other places only. Opened again, it counts again.'
printf '\nTo close a gap, make the change by hand and write the test that fails with it and passes without it. Found by %s. The next look is in a month, or when somebody starts the workflow CI by hand.%s\n' "$RUN" "$settle" >>"$found/body"

issues=$(gh issue list --author 'github-actions[bot]' --state open --limit 1000 --json number,title --jq "[.[] | select(.title == \"$title\").number] | join(\" \")")
read -r open older <<<"$issues" || true
for issue in ${older:-}; do gh issue close "$issue" --comment "Goes on in #$open."; done # it was opened again
if ! grep -q '^###' "$found/list"; then
  # Before the end of a round nobody knows whether that stays so.
  [ "$more" = false ] || exit 0
  [ -z "$open" ] || gh issue close "$open" --comment "Nothing is left that the tests miss: $RUN"
elif [ -n "$open" ]; then
  # A changed text sends no message, a comment does.
  places() { grep '^[#-]' | sed 's/](http[^)]*)//'; }
  before=$(gh issue view "$open" --json body --jq .body | places) || true
  gh issue edit "$open" --body-file "$found/body"
  [ "$before" = "$(places <"$found/body")" ] || gh issue comment "$open" --body "Looked again, with another result: $RUN"
else
  bash "$(dirname "$0")/open.sh" "$title" "$found/body"
fi

# A badge says what the whole round found.
[ "$more" = false ] || exit 0
read -r score colour < <(jq -r '[.[].files[].mutations[].status] | (map(select(. == "KILLED")) | length) as $k | (map(select(IN("LIVED", "FLAKY", "NOT COVERED"))) | length) as $l
  | if $k + $l == 0 then "- -" else ($k * 1000 / ($k + $l) | floor / 10) as $s
    | "\($s)% \(if $s >= 85 then "brightgreen" elif $s >= 75 then "green" elif $s >= 50 then "yellow" elif $s >= 30 then "orange" else "red" end)" end' "$found/all")
[ "$score" = - ] || bash "$(dirname "$0")/badge.sh" "${BADGE:-mutation.json}" mutation "$score" "$colour"
