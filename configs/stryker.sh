#!/usr/bin/env bash
# stryker.sh: the mutation tests of a web package, with the Stryker it brings along. What
# a run found is kept for 90 days, so a package too large for one night goes on the next.
#   stryker.sh fetch <folder> <kept>  gets the newest results that were kept for the package
#                                     in this folder: kept.json, a report of all it tried,
#                                     and state.json, see `run`
#   stryker.sh due <kept>             ends well when it is to run now: when a round is open,
#                                     four weeks after the last one, or with BY_HAND
#   stryker.sh run <kept> <until>     goes on until this second, started in the package
#   stryker.sh report <folder> <kept> says what was found in the form that mutants.sh reads
set -euo pipefail

fetch() {
  local id
  # A request from a fork can leave a file under any name. Only what ran here, on this branch, counts.
  id=$(gh api -X GET 'repos/{owner}/{repo}/actions/artifacts' -f "name=stryker-${1//\//+}" -F per_page=100 --jq '[.artifacts[]
    | select((.expired | not) and .workflow_run.head_branch == env.GITHUB_REF_NAME and .workflow_run.head_repository_id == .workflow_run.repository_id)]
    | max_by(.created_at).id // empty')
  [ -n "$id" ] || return 0
  mkdir -p "$2"
  gh api "repos/{owner}/{repo}/actions/artifacts/$id/zip" >"$2/zip"
  unzip -qo "$2/zip" -d "$2"
  rm "$2/zip"
}

due() {
  [ -f "$1/state.json" ] && [ "${BY_HAND:-}" != true ] || return 0
  jq -e --argjson now "$(date +%s)" '(.done | not) or $now - .began > 27 * 86400' "$1/state.json" >/dev/null
}

# state.json: whether the round is through, when it began, the nights it took so far, when the
# package last started anew and whether it was through in one night then, the commit of the
# results, and whether the score is below the one the package asks for.
run() {
  local kept=$1 state now stryker clock started code=0 through=false
  now=$(date +%s)
  mkdir -p "$kept"
  state=$(cat "$kept/state.json" 2>/dev/null) || state='{"done": true, "short": true, "anew": 0}'
  if [ "$(jq .done <<<"$state")" = true ]; then
    # What is through in one night starts anew each month, and notices what another package
    # broke. Anything else tries only what changed since, and starts anew after half a year.
    state=$(jq -c --argjson now "$now" 'if .short or $now - .anew > 182 * 86400 then {short: true, anew: $now} else {short, anew} end
      | {done: false, began: $now, nights: 0} + .' <<<"$state")
    [ "$(jq .anew <<<"$state")" != "$now" ] || rm -f "$kept/kept.json"
  fi
  rm -rf reports/mutation
  started=$(mktemp)
  # Without GITHUB_ACTIONS, because vitest would write a line at each test that fails, and
  # here one has to fail for every change. Below the runner's priority, or GitHub loses it.
  # The option of node: "Zone Allocation failed" in JSON.stringify on very large reports.
  set -m
  GITHUB_ACTIONS=false nice -n 10 node --no-json-stringify-fast-path node_modules/@stryker-mutator/core/bin/stryker.js run \
    --incremental --incrementalFile "$kept/kept.json" --reporters json,progress-append-only --maxTestRunnerReuse 200 &
  stryker=$!
  # Not timeout(1): with -s INT and -k the one of Ubuntu 26.04 kills at once. The interrupt
  # goes to Stryker alone, which saves what it has and ends its helpers.
  (sleep $(($2 - now)) && kill -INT "$stryker" && sleep 300 && kill -KILL -- "-$stryker") 2>/dev/null &
  clock=$!
  set +m
  wait "$stryker" || code=$?
  kill -- "-$clock" 2>/dev/null || true
  # Stryker ends with 1 below the score a package asks for, so its report says that it is through.
  [ ! -f reports/mutation/mutation.json ] || through=true
  # Not whether there are more answers than before: a change of the code takes some away.
  { [ "$kept/kept.json" -nt "$started" ] && jq -e .files "$kept/kept.json" >/dev/null; } || {
    echo "::error::Stryker came to no answer in this night (exit code $code), see above"
    exit 1
  }
  jq -c --argjson through "$through" --argjson code "$code" --arg commit "$(git rev-parse HEAD)" \
    '.nights += 1 | .done = $through | .commit = $commit | .below = ($through and $code != 0) | if $through then .short = (.short and .nights == 1) else . end' <<<"$state" >"$kept/state.json"
  cat "$kept/state.json"
  [ -z "${GITHUB_OUTPUT:-}" ] || echo saved=true >>"$GITHUB_OUTPUT"
  [ "$through" = true ] || [ "$(jq .nights "$kept/state.json")" -lt 40 ] || {
    echo '::error::These mutation tests come to no end, not in 40 nights'
    exit 1
  }
}

report() {
  jq -c --arg dir "$1" --slurpfile state "$2/state.json" '
    def code($lines): .location as {$start, $end} | $lines[$start.line - 1] // ""
      | if $end.line == $start.line then .[$start.column - 1:$end.column - 1] else .[$start.column - 1:] end;
    {Killed: "KILLED", Timeout: "KILLED", Survived: "LIVED", NoCoverage: "NOT COVERED"} as $status
    | {$dir, more: ($state[0].done | not), below: $state[0].below, commit: $state[0].commit, files: [.files | to_entries[]
        | .key as $file | (.value.source | split("\n")) as $lines | {mutations: [
          .value.mutants[] | select($status[.status]) | {id: "\($file):\(.mutatorName)#\(.id)", text: (.location.start.line as $n | $lines[([$n - 2, 0] | max):.location.end.line] | join("\n")),
            line: .location.start.line, column: .location.start.column,
            status: $status[.status], kind: .mutatorName, original: code($lines), mutated: (.replacement // "")}]}]}' "$2/kept.json"
}

"$@"
