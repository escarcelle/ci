#!/usr/bin/env bash
# Tests configs/stryker.sh against a gh that knows some kept results, and a node that
# stands for Stryker: it answers one change a second until it is through or interrupted.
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
case $2 in
  *actions/artifacts\?*) echo "$2" >>"$ROOT/asked" && jq -r "$4" "$ROOT/artifacts" ;;
  */zip) echo "$2" >>"$ROOT/asked" && cat "$ROOT/zip" ;;
  *) exit 9 ;;
esac
STUB
cat >"$root/bin/node" <<'STUB'
#!/usr/bin/env bash
echo "$GITHUB_ACTIONS $*" >"$ROOT/started"
kept=$(sed 's/.*--incrementalFile \([^ ]*\).*/\1/' <<<"$*")
n=$(jq '.files.a.mutants | length' "$kept" 2>/dev/null || echo 0)
save() { jq -nc --argjson n "$n" '{files: {a: {mutants: [range($n) | {status: "Killed"}]}}}' >"$kept"; }
trap 'save; exit 130' INT
while [ "$n" -lt "$CHANGES" ]; do
  [ -z "${BROKEN:-}" ] || exit 1
  sleep 1 && n=$((n + 1))
done
save
mkdir -p reports/mutation && cp "$kept" reports/mutation/mutation.json
exit "${SCORE:-0}"
STUB
chmod +x "$root/bin/gh" "$root/bin/node"
export PATH=$root/bin:$PATH ROOT=$root GITHUB_REF_NAME=dev
kept=$root/kept

mkdir "$root/package" && cd "$root/package" || exit 1
CHANGES=2 SCORE=1 bash "$configs/stryker.sh" run "$kept" 60 >/dev/null
is 'through in one night, also below the score it asks for' "$? $(cat "$kept/state")" '0 1 done'
is 'vitest does not write at each test' "$(cut -d' ' -f1 "$root/started")" false
rm -r "$kept"
CHANGES=5 bash "$configs/stryker.sh" run "$kept" 2 >"$root/said" 2>&1
is 'a night that is too short keeps what it has' "$? $(cat "$kept/state")" '0 1 more'
CHANGES=5 bash "$configs/stryker.sh" run "$kept" 60 >/dev/null
is 'the next one goes on' "$? $(cat "$kept/state") $(jq '.files.a.mutants | length' "$kept/kept.json")" '0 2 done 5'
CHANGES=9 BROKEN=1 bash "$configs/stryker.sh" run "$kept" 60 >/dev/null
is 'a night without any answer is red' "$? $(cat "$kept/state")" '1 2 done'

cat >"$root/artifacts" <<'JSON'
{"artifacts": [
  {"id": 1, "created_at": "2026-12-01T03:00:00Z", "expired": false, "workflow_run": {"head_branch": "dev", "head_repository_id": 5, "repository_id": 5}},
  {"id": 2, "created_at": "2026-12-02T03:00:00Z", "expired": false, "workflow_run": {"head_branch": "dev", "head_repository_id": 5, "repository_id": 5}},
  {"id": 3, "created_at": "2026-12-03T03:00:00Z", "expired": false, "workflow_run": {"head_branch": "dev", "head_repository_id": 6, "repository_id": 5}},
  {"id": 4, "created_at": "2026-12-04T03:00:00Z", "expired": false, "workflow_run": {"head_branch": "feat/x", "head_repository_id": 5, "repository_id": 5}},
  {"id": 5, "created_at": "2026-12-05T03:00:00Z", "expired": true, "workflow_run": {"head_branch": "dev", "head_repository_id": 5, "repository_id": 5}}
]}
JSON
python3 -I -c 'import sys, zipfile; z = zipfile.ZipFile(sys.argv[1], "w"); z.writestr("state", "3 more\n"); z.writestr("kept.json", "{}")' "$root/zip"
bash "$configs/stryker.sh" fetch sse/web "$root/fetched"
is 'the newest results of this branch, and none of a fork' "$(cat "$root/asked")" $'repos/{owner}/{repo}/actions/artifacts?name=stryker-sse+web&per_page=100\nrepos/{owner}/{repo}/actions/artifacts/2/zip'
is 'they lie where they were asked for' "$(cat "$root/fetched/state") $(ls "$root/fetched")" $'3 more kept.json\nstate'
echo '{"artifacts": []}' >"$root/artifacts"
bash "$configs/stryker.sh" fetch . "$root/none"
is 'none is no fault' "$? $([ -e "$root/none" ] && echo there)" '0 '

mkdir "$root/r" && echo '4 more' >"$root/r/state"
cat >"$root/r/kept.json" <<'JSON'
{"files": {"src/a.ts": {"source": "const a = b > 1;\nif (a) {\n  go();\n}\n", "mutants": [
  {"id": "1", "status": "Survived", "mutatorName": "EqualityOperator", "replacement": "b >= 1", "location": {"start": {"line": 1, "column": 11}, "end": {"line": 1, "column": 16}}},
  {"id": "2", "status": "NoCoverage", "mutatorName": "BlockStatement", "replacement": "{}", "location": {"start": {"line": 2, "column": 8}, "end": {"line": 4, "column": 2}}},
  {"id": "3", "status": "Timeout", "mutatorName": "X", "location": {"start": {"line": 1, "column": 1}, "end": {"line": 1, "column": 2}}},
  {"id": "4", "status": "CompileError", "mutatorName": "X", "location": {"start": {"line": 1, "column": 1}, "end": {"line": 1, "column": 2}}}
]}}}
JSON
is 'a report as mutants.sh reads it' "$(bash "$configs/stryker.sh" report web "$root/r" | jq -c '.dir, .more, (.files[].mutations[] | [.id, .line, .column, .status, .kind, .original, .mutated])')" \
  $'"web"\ntrue\n["src/a.ts:1",1,11,"LIVED","EqualityOperator","b > 1","b >= 1"]\n["src/a.ts:2",2,8,"NOT COVERED","BlockStatement","{","{}"]\n["src/a.ts:3",1,1,"KILLED","X","c",""]'

[ "$failures" = 0 ] || { echo "$failures failed" && exit 1; }
