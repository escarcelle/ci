#!/usr/bin/env bash
# open.sh <title> <file>: opens an issue that a machine may repair, see "Issues for a bot" in
# the README. Whoever reads it knows nothing else, so the file names the check, the place, how
# to see the fault again and when it is repaired.
set -euo pipefail
label='for a bot'
issue=$(gh issue create --title "$1" --assignee cplieger --body-file "$2")
echo "$issue" >&2
# The label comes last: before it, nobody but us can write there any more.
gh issue lock "$issue" >&2
gh label create "$label" --force --color 1d76db --description 'Written by a run of this repository. A machine may repair it' >&2
gh issue edit "$issue" --add-label "$label" >&2
