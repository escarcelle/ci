#!/usr/bin/env bash
# mutants.sh <folder>: writes what the mutation tests found into one issue and a badge.
# The folder holds a report of gremlins for each Go module, with its `dir` added, or what
# `stryker.sh report` made of each web package. RUN is the page of this run. The issue
# closes when nothing is left to say. TITLE, BADGE and MARK are other words for them.
#
# For Go it runs in the repository and leaves out what .github/no-difference.txt names: on
# each line a place, and the reason why a change there makes no difference. A place goes by
# its function and by what stands on its line, so it never covers another one.
set -euo pipefail

title=${TITLE:-Changes that no test notices}
# shellcheck disable=SC2016 # Markdown
mark=${MARK:-'a line in `.github/no-difference.txt` with the name of the place, which ends its entry here, and the reason'}
found=$(mktemp -d)
find "$1" -name '*.json' -exec cat {} + | jq -s . >"$found/all"
: >"$found/faults"
if [ -z "${TITLE:-}" ]; then
  jq -r '.[] | (if .dir == "." then "" else "\(.dir)/" end) as $dir | .files[].mutations[]
    | select(.status == "LIVED" or .status == "FLAKY") | [$dir + .id, .line] | @tsv' "$found/all" \
    | while IFS=$'\t' read -r id line; do
      printf '%s\t%s@%s\n' "$id" "$id" "$(sed -n "${line}p" "${id%%:*}" | tr -d '[:space:]' | sha256sum | cut -c1-6)"
    done | jq -Rn '[inputs | split("\t") | {(.[0]): .[1]}] | add // {}' >"$found/places"
  known=.github/no-difference.txt
  [ -f "$known" ] || known=/dev/null
  jq --slurpfile places "$found/places" --rawfile known "$known" '
    [$known | splits("\n") | select(test("^\\s*(#|$)") | not) | [splits("\\s+") | select(. != "")] | {place: .[0], why: (length > 1)}] as $known
    | map((if .dir == "." then "" else "\(.dir)/" end) as $dir | .files[].mutations |= map(. + {place: $places[0][$dir + .id]}))
    | [.[].files[].mutations[].place | values] as $there
    | {all: map(.files[].mutations |= map(select(.place as $p | any($known[]; .why and .place == $p) | not))),
       faults: [$known[] | if .why | not then "- `\(.place)` has no reason, so it does not count."
         elif .place as $p | any($there[]; . == $p) then empty
         else "- `\(.place)` is gone, or a test notices it now. Take its line out." end]}' "$found/all" >"$found/both"
  jq .all "$found/both" >"$found/all"
  jq -r '.faults | if . == [] then empty else "\n### .github/no-difference.txt\n", .[] end' "$found/both" >"$found/faults"
fi
jq -r --arg at "$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/blob" --arg commit "$GITHUB_SHA" '
  def code: gsub("\\s+"; " ") | sub("^ "; "") | gsub("`(?=`)"; "` ") | if length > 160 then .[:160] + " …" else . end | "`` \(.) ``";
  [.[] | .dir as $dir | (.commit // $commit) as $commit | .files[].mutations[] | {$commit, file: (if $dir == "." then "" else "\($dir)/" end + (.id | split(":")[0]))} + .] as $all
  | ($all | map(select(.status == "LIVED" or .status == "FLAKY")) | sort_by(.file, .line, .column)) as $lived
  | ($all | map(select(.status == "NOT COVERED"))) as $untested
  | ($all | map(select(.status | IN("TIMED OUT", "RUN TIMED OUT", "ERRORED"))) | length) as $unknown
  | ($all | map(select(.status == "KILLED")) | length) as $noticed
  | "One small thing at a time was changed in the program, and its tests ran each time. They noticed \($noticed) of \($noticed + ($lived + $untested | length)) changes. A mistake in one of the places below would not be noticed either.",
    (.[] | select(.below) | "\nThe tests in \(.dir) notice less than its own settings ask for."),
    ($lived | group_by(.file)[] | "\n### \(.[0].file)\n",
      (.[] | "- [Line \(.line), column \(.column)](\($at)/\(.commit)/\(.file)#L\(.line)), \(.kind // (.type | ascii_downcase | gsub("_"; "-")))\(if .status == "FLAKY" then ", noticed only sometimes" else "" end)" + if .mutated then ": \(.mutated | code) in place of \(.original | code)" else "" end + if .place then " `\(.place)`" else "" end)),
    if ($untested | length) > 0 then "\n### Where no test runs\n", ($untested | group_by(.file)[] | "- \(.[0].file): \(length) changes") else empty end,
    if any(.[]; .more) then "\nThis is not all yet: it takes several nights, and the next one goes on." else empty end,
    if $unknown > 0 then "\n\($unknown) more gave no answer, because the program then ran without an end or took all the memory." else empty end' "$found/all" >"$found/list"
cat "$found/faults" >>"$found/list"

# An issue holds 65,536 characters.
LC_ALL=C awk '(n += length + 1) > 60000 { print "\nThe list goes on, but an issue holds no more. All of it is in the reports of the run."; exit } 1' "$found/list" >"$found/body"
# shellcheck disable=SC2016 # Markdown
printf '\nTo close a gap, make the change by hand and write the test that fails with it and passes without it. Found by %s. The next look is in a month, or when somebody starts the workflow CI by hand. A change that makes no difference can stay: %s takes it off the list.\n' "$RUN" "$mark" >>"$found/body"

open=$(gh issue list --author 'github-actions[bot]' --state open --limit 1000 --json number,title --jq "[.[] | select(.title == \"$title\").number][0] // empty")
if ! grep -q '^###' "$found/list"; then
  # Before the end of a round nobody knows whether that stays so.
  [ "$(jq 'any(.[]; .more)' "$found/all")" = false ] || exit 0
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
[ "$(jq 'any(.[]; .more)' "$found/all")" = false ] || exit 0
read -r score colour < <(jq -r '[.[].files[].mutations[].status] | (map(select(. == "KILLED")) | length) as $k | (map(select(IN("LIVED", "FLAKY", "NOT COVERED"))) | length) as $l
  | if $k + $l == 0 then "- -" else ($k * 1000 / ($k + $l) | floor / 10) as $s
    | "\($s)% \(if $s >= 85 then "brightgreen" elif $s >= 75 then "green" elif $s >= 50 then "yellow" elif $s >= 30 then "orange" else "red" end)" end' "$found/all")
[ "$score" = - ] || bash "$(dirname "$0")/badge.sh" "${BADGE:-mutation.json}" mutation "$score" "$colour"
