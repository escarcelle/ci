#!/usr/bin/env bash
# Tests configs/stryker.sh against a gh that knows some kept results, and a node that
# stands for Stryker: it answers one change a second until it is through or interrupted.
# At the end what it reports goes through configs/mutants.sh.
set -uo pipefail
configs=$(cd -- "$(dirname -- "$0")/../../configs" && pwd)
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
failures=0
is() { # is <label> <what came> <what has to come>
  if [ "$2" = "$3" ]; then printf '  PASS  %s\n' "$1"; else
    printf '  FAIL  %s\n%s\n  not\n%s\n' "$1" "$2" "$3"
    failures=$((failures + 1))
  fi
}

mkdir "$root/bin"
cat >"$root/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  'api -X GET '*/artifacts\ *) echo "$6" >>"$ROOT/asked" && jq -r "${10}" "$ROOT/artifacts" ;;
  api\ */zip) echo "$2" >>"$ROOT/asked" && cat "$ROOT/zip" ;;
  'issue list'*) cat "$ROOT/open" 2>/dev/null || true ;;
  'api --paginate -X GET repos/o/r/issues -f state=closed '*) ;;
  'issue create'*) echo "opened $4" >>"$ROOT/orders" && cat "${@: -1}" >"$ROOT/issue" && echo https://s/9 ;;
  'issue lock https://s/9') echo locked >>"$ROOT/orders" ;;
  'label create for a bot '*) ;;
  'issue edit https://s/9 --add-label for a bot') echo marked >>"$ROOT/orders" ;;
  'issue close'*) echo closed >>"$ROOT/orders" ;;
  'api '*matching-refs*) echo refs/heads/badges ;;
  'api '*contents\?*) ;;
  'api -X PUT '*) echo "badge ${4##*/}" >>"$ROOT/orders" ;;
  *) exit 9 ;;
esac
STUB
cat >"$root/bin/node" <<'STUB'
#!/usr/bin/env bash
echo "$GITHUB_ACTIONS $*" >"$ROOT/started"
kept=$(sed 's/.*--incrementalFile \([^ ]*\).*/\1/' <<<"$*")
n=$(jq '.files.a.mutants | length' "$kept" 2>/dev/null || echo 0)
echo "began at $n" >>"$ROOT/started"
n=$((n > ${VOID:-0} ? n - ${VOID:-0} : 0))
save() { jq -nc --argjson n "$n" '{files: {a: {mutants: [range($n) | {status: "Killed"}]}}}' >"$kept"; }
trap 'save; exit 130' INT
while [ "$n" -lt "$CHANGES" ]; do
  [ -z "${BROKEN:-}" ] || { [ "$BROKEN" != half ] || printf '{"files": {' >"$kept" && exit 1; }
  sleep 1 && n=$((n + 1))
done
save
mkdir -p reports/mutation && cp "$kept" reports/mutation/mutation.json
exit "${SCORE:-0}"
STUB
chmod +x "$root/bin/gh" "$root/bin/node"
export PATH=$root/bin:$PATH ROOT=$root GITHUB_REF_NAME=dev GITHUB_OUTPUT=$root/output
kept=$root/kept

mkdir "$root/package" && cd "$root/package" && git init -q . && git -c user.name=a -c user.email=a@b commit -q --allow-empty -m x || exit 1
night() { # night <seconds>: runs it, and says how it ended, what is kept of it and with how many answers
  : >"$root/output"
  bash "$configs/stryker.sh" run "$kept" $(($(date +%s) + $1)) >"$root/said" 2>&1
  echo "$? $(jq -r '"\(.nights) \(.done) \(.short) \(.below)"' "$kept/state.json") $(jq '.files.a.mutants | length' "$kept/kept.json" 2>/dev/null) $(cat "$root/output")"
}
due() { bash "$configs/stryker.sh" due "$kept" && echo due || echo 'not due'; }
later() { jq -c '.began -= 28 * 86400' "$kept/state.json" >"$root/s" && mv "$root/s" "$kept/state.json"; }

is 'due when nothing is kept' "$(due)" due
is 'through in one night, also below the score it asks for' "$(CHANGES=2 SCORE=1 night 60)" '0 1 true true true 2 saved=true'
is 'vitest does not write at each test' "$(head -1 "$root/started" | cut -d' ' -f1)" false
is 'the commit is kept' "$(jq -r .commit "$kept/state.json")" "$(git rev-parse HEAD)"
is 'not due the day after' "$(due)" 'not due'
is 'but by hand' "$(BY_HAND=true due)" due
later
is 'due after four weeks' "$(due)" due
is 'a small one starts anew' "$(CHANGES=2 night 60 && grep began "$root/started")" $'0 1 true true false 2 saved=true\nbegan at 0'
later
is 'a night without any answer is red and keeps nothing' "$(CHANGES=9 BROKEN=1 night 60)" '1 1 true true false  '
is 'and it stays due' "$(due)" due
is 'nor do results count that break off in the middle' "$(CHANGES=9 BROKEN=half night 60)" '1 1 true true false  '
rm -r "$kept"
is 'a night that is too short keeps what it has' "$(CHANGES=6 night 3 | sed 's/ [0-9]* saved/ N saved/')" '0 1 false true false N saved=true'
is 'the next night goes on' "$(due)" due
is 'also when a change of the code took answers away' "$(CHANGES=60 VOID=2 night 1 | sed 's/ [0-9]* saved/ N saved/')" '0 2 false true false N saved=true'
is 'until it is through' "$(CHANGES=6 night 60)" '0 3 true false false 6 saved=true'
later
is 'a large one keeps its answers' "$(CHANGES=7 night 60 && grep began "$root/started")" $'0 1 true false false 7 saved=true\nbegan at 6'
is 'but starts anew after half a year' "$(jq -c '.anew -= 183 * 86400' "$kept/state.json" >"$root/s" && mv "$root/s" "$kept/state.json" && CHANGES=2 night 60 && grep began "$root/started")" $'0 1 true true false 2 saved=true\nbegan at 0'
jq -c '.done = false | .nights = 39' "$kept/state.json" >"$root/s" && mv "$root/s" "$kept/state.json"
is 'one that comes to no end is red, and goes on' "$(CHANGES=99 night 1 | sed 's/ [0-9]* saved/ N saved/')" '1 40 false true false N saved=true'

cat >"$root/artifacts" <<'JSON'
{"artifacts": [
  {"id": 1, "created_at": "2026-12-01T03:00:00Z", "expired": false, "workflow_run": {"head_branch": "dev", "head_repository_id": 5, "repository_id": 5}},
  {"id": 2, "created_at": "2026-12-02T03:00:00Z", "expired": false, "workflow_run": {"head_branch": "dev", "head_repository_id": 5, "repository_id": 5}},
  {"id": 3, "created_at": "2026-12-03T03:00:00Z", "expired": false, "workflow_run": {"head_branch": "dev", "head_repository_id": 6, "repository_id": 5}},
  {"id": 4, "created_at": "2026-12-04T03:00:00Z", "expired": false, "workflow_run": {"head_branch": "feat/x", "head_repository_id": 5, "repository_id": 5}},
  {"id": 5, "created_at": "2026-12-05T03:00:00Z", "expired": true, "workflow_run": {"head_branch": "dev", "head_repository_id": 5, "repository_id": 5}}
]}
JSON
python3 -I -c 'import sys, zipfile; z = zipfile.ZipFile(sys.argv[1], "w"); z.writestr("state.json", "{}"); z.writestr("kept.json", "{}")' "$root/zip"
bash "$configs/stryker.sh" fetch sse/web "$root/fetched"
is 'the newest results of this branch, and none of a fork' "$(cat "$root/asked")" $'name=stryker-sse+web\nrepos/{owner}/{repo}/actions/artifacts/2/zip'
is 'they lie where they were asked for' "$(ls "$root/fetched")" $'kept.json\nstate.json'
echo '{"artifacts": []}' >"$root/artifacts"
bash "$configs/stryker.sh" fetch . "$root/none"
is 'none is no fault' "$? $([ -e "$root/none" ] && echo there)" '0 '

mkdir "$root/r" "$root/found"
cat >"$root/r/kept.json" <<'JSON'
{"files": {"src/a.ts": {"source": "const a = b > 1;\nif (a) {\n  go();\n}\n", "mutants": [
  {"id": "1", "status": "Survived", "mutatorName": "EqualityOperator", "replacement": "b >= 1", "location": {"start": {"line": 1, "column": 11}, "end": {"line": 1, "column": 16}}},
  {"id": "2", "status": "NoCoverage", "mutatorName": "BlockStatement", "replacement": "{}", "location": {"start": {"line": 2, "column": 8}, "end": {"line": 4, "column": 2}}},
  {"id": "3", "status": "Timeout", "mutatorName": "X", "location": {"start": {"line": 1, "column": 1}, "end": {"line": 1, "column": 2}}},
  {"id": "6", "status": "Survived", "mutatorName": "ConditionalExpression", "replacement": "true", "location": {"start": {"line": 1, "column": 11}, "end": {"line": 1, "column": 16}}},
  {"id": "5", "status": "Survived", "mutatorName": "ConditionalExpression", "replacement": "true", "location": {"start": {"line": 1, "column": 11}, "end": {"line": 1, "column": 12}}},
  {"id": "4", "status": "CompileError", "mutatorName": "X", "location": {"start": {"line": 1, "column": 1}, "end": {"line": 1, "column": 2}}}
]}}}
JSON
export GITHUB_SERVER_URL=https://s GITHUB_REPOSITORY=o/r GITHUB_SHA=of-tonight RUN=https://run TITLE='The web' BADGE=mutation-ts.json
tell() { # tell <state>: the orders that mutants.sh gives
  echo "$1" >"$root/r/state.json"
  : >"$root/orders"
  bash "$configs/stryker.sh" report web "$root/r" >"$root/found/1.json" && bash "$configs/mutants.sh" "$root/found" || echo "code $?"
  cat "$root/orders"
}
is 'an issue and a badge' "$(tell '{"done": true, "below": true, "commit": "c1"}')" $'opened The web\nlocked\nmarked\nbadge mutation-ts.json'
name() { printf 'web/src/a.ts:%s@%s' "$1" "$(printf %s "$2" | sha256sum | cut -c1-6)"; }
is 'with the place, at the commit that was tried' "$(grep '^- .*\(Equality\|Block\)' "$root/issue")" \
  "- [Line 1, column 11](https://s/o/r/blob/c1/web/src/a.ts#L1), EqualityOperator: \`\` b >= 1 \`\` in place of \`\` b > 1 \`\` \`$(name EqualityOperator 'const a = b > 1; b > 1 b >= 1')\`
- [Line 2, column 8](https://s/o/r/blob/c1/web/src/a.ts#L2), BlockStatement, where no test runs: \`\` {} \`\` in place of \`\` { \`\` \`$(name BlockStatement 'const a = b > 1; if (a) { go(); } { {}')\`"
names() { grep '^- .*Conditional' "$root/issue" | sed 's/.* place of //' | sort; }
before=$(names)
jq '.files[].mutants |= reverse' "$root/r/kept.json" >"$root/s" && mv "$root/s" "$root/r/kept.json"
tell '{"done": true, "below": true, "commit": "c1"}' >/dev/null
is 'two changes that begin at one place keep their names in any order' "$(names)" "$before"
is 'and those differ' "$(names | sed 's/.* //' | uniq | wc -l)" 2
is 'and the score that is too low' "$(grep -c 'The tests in web notice less than' "$root/issue")" 1
is 'before the end no badge' "$(tell '{"done": false, "below": false, "commit": "c1"}')" $'opened The web\nlocked\nmarked'
is 'and it says so' "$(grep -c 'This is not all yet' "$root/issue")" 1
jq -c '.files[].mutants |= map(select(.status == "Timeout"))' "$root/r/kept.json" >"$root/s" && mv "$root/s" "$root/r/kept.json"
echo 7 >"$root/open"
is 'an open issue stays open before the end' "$(tell '{"done": false, "below": false, "commit": "c1"}')" ''
is 'and is closed after it' "$(tell '{"done": true, "below": false, "commit": "c1"}')" $'closed\nbadge mutation-ts.json'

[ "$failures" = 0 ] || { echo "$failures failed" && exit 1; }
