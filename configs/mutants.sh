#!/usr/bin/env bash
# mutants.sh <folder>: writes what the mutation tests found into one issue and a badge.
# The folder holds a report of gremlins for each Go module, with its `dir` added. RUN is
# the page of this run. The issue closes when nothing is left to say.
set -euo pipefail

title='Changes that no test notices'
found=$(mktemp -d)
find "$1" -name '*.json' -exec cat {} + | jq -s . >"$found/all"
jq -r --arg at "$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/blob/$GITHUB_SHA" '
  def code: gsub("\\s+"; " ") | sub("^ "; "") | gsub("`(?=`)"; "` ") | if length > 160 then .[:160] + " …" else . end | "`` \(.) ``";
  # file_name begins at the packages of the job, id at the module.
  [.[] | .dir as $dir | .files[].mutations[] | {file: (if $dir == "." then "" else "\($dir)/" end + (.id | split(":")[0]))} + .] as $all
  | ($all | map(select(.status == "LIVED" or .status == "FLAKY")) | sort_by(.file, .line, .column)) as $lived
  | ($all | map(select(.status == "NOT COVERED"))) as $untested
  | ($all | map(select(.status | IN("TIMED OUT", "RUN TIMED OUT", "ERRORED"))) | length) as $unknown
  | ($all | map(select(.status == "KILLED")) | length) as $noticed
  | "One small thing at a time was changed in the program, and its tests ran each time. They noticed \($noticed) of \($noticed + ($lived + $untested | length)) changes. A mistake in one of the places below would not be noticed either.",
    ($lived | group_by(.file)[] | "\n### \(.[0].file)\n",
      (.[] | "- [Line \(.line), column \(.column)](\($at)/\(.file)#L\(.line)C\(.column)), \(.type | ascii_downcase | gsub("_"; "-"))\(if .status == "FLAKY" then ", noticed only sometimes" else "" end)" + if .mutated then ": \(.mutated | code) in place of \(.original | code)" else "" end)),
    if ($untested | length) > 0 then "\n### Where no test runs\n", ($untested | group_by(.file)[] | "- \(.[0].file): \(length) changes") else empty end,
    if $unknown > 0 then "\n\($unknown) more gave no answer, because the program then ran without an end or took all the memory." else empty end' "$found/all" >"$found/list"

# An issue holds 65,536 characters.
LC_ALL=C awk '(n += length + 1) > 60000 { print "\nThe list goes on, but an issue holds no more. All of it is in the reports of the run."; exit } 1' "$found/list" >"$found/body"
# shellcheck disable=SC2016 # Markdown
printf '\nFound by %s. The next look is in a month, or when somebody starts the workflow CI by hand. A change that makes no difference can stay: a comment `//nomutant:<kind>` on its line, with the reason, takes it off the list.\n' "$RUN" >>"$found/body"

open=$(gh issue list --author 'github-actions[bot]' --state open --limit 1000 --json number,title --jq "[.[] | select(.title == \"$title\").number][0] // empty")
if ! grep -q '^###' "$found/list"; then
  [ -z "$open" ] || gh issue close "$open" --comment "Nothing is left that the tests miss: $RUN"
elif [ -n "$open" ]; then
  # A changed text sends no message, a comment does.
  before=$(gh issue view "$open" --json body --jq .body | head -1)
  gh issue edit "$open" --body-file "$found/body"
  [ "$before" = "$(head -1 "$found/body")" ] || gh issue comment "$open" --body "Looked again, with another result: $RUN"
else
  gh issue create --title "$title" --assignee cplieger --body-file "$found/body"
fi

read -r score colour < <(jq -r '[.[].files[].mutations[].status] | (map(select(. == "KILLED")) | length) as $k | (map(select(IN("LIVED", "FLAKY", "NOT COVERED"))) | length) as $l
  | if $k + $l == 0 then "- -" else ($k * 1000 / ($k + $l) | floor / 10) as $s
    | "\($s)% \(if $s >= 85 then "brightgreen" elif $s >= 75 then "green" elif $s >= 50 then "yellow" elif $s >= 30 then "orange" else "red" end)" end' "$found/all")
[ "$score" = - ] || bash "$(dirname "$0")/badge.sh" mutation.json mutation "$score" "$colour"
