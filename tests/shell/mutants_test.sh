#!/usr/bin/env bash
# Tests what configs/mutants.sh makes of the reports of two Go modules, and of an issue that
# was closed, against a gh that notes its orders. The form of a web package's report is
# tested in stryker_test.sh.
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

mkdir -p "$root/bin" "$root/repo/tool" "$root/found"
cat >"$root/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  'api --paginate -X GET repos/o/r/issues -f state=closed -f creator=github-actions[bot] '*) jq -r "${@: -1}" "$ROOT/closed" ;;
  'issue list'*) cat "$ROOT/open" ;;
  'issue view 7'*) cat "$ROOT/issue" 2>/dev/null || true ;;
  'issue edit 7 --body-file'*) cp "${@: -1}" "$ROOT/issue" ;;
  'issue comment 7'*) echo commented >>"$ROOT/orders" ;;
  'issue close 7'*) echo closed >>"$ROOT/orders" ;;
  'issue create'*) echo "opened $4" >>"$ROOT/orders" && cp "${@: -1}" "$ROOT/issue" && echo https://s/9 ;;
  'issue lock '* | 'label create '* | 'issue edit https://s/9 '*) ;;
  'api '*matching-refs*) echo refs/heads/badges ;;
  'api '*contents\?*) ;;
  'api -X PUT '*) printf '%s\n' "$@" | sed -n 's/^content=//p' | base64 -d | jq -r '"badge \(.message)"' >>"$ROOT/orders" ;;
  *) echo "gh $*" >&2 && exit 9 ;;
esac
STUB
chmod +x "$root/bin/gh"
export PATH=$root/bin:$PATH ROOT=$root GITHUB_SERVER_URL=https://s GITHUB_REPOSITORY=o/r GITHUB_SHA=c1 RUN=https://run GITHUB_REF_NAME=dev
cd "$root/repo" || exit 1
printf 'package a\n\nfunc f(n int) bool { return n > 1 }\n' >a.go
program() { printf 'package main\n\n%s\n' "$1" >tool/b.go; }
program 'var room = 2 * 3'
report() { # report <dir> <places as [id, type, status, line]>
  jq -nc --arg dir "$1" --argjson all "$2" '{$dir, files: [{mutations: [$all[] | {id: .[0], type: .[1], status: .[2], line: .[3], column: 5}]}]}'
}
report . '[["a.go:f:CONDITIONALS_BOUNDARY#1", "CONDITIONALS_BOUNDARY", "LIVED", 3], ["a.go:f:CONDITIONALS_NEGATION#1", "CONDITIONALS_NEGATION", "KILLED", 3]]' >"$root/found/0.json"
report tool '[["b.go:ARITHMETIC_BASE#1", "ARITHMETIC_BASE", "LIVED", 3]]' >"$root/found/1.json"
closed() { # closed <by whom> <title> <body>
  jq -n --arg by "$1" --arg title "$2" --arg body "$3" '[{$title, $body, closed_by: {login: $by}}]' >"$root/closed"
}
look() { # look [<number of the open issue>]: what becomes of the issue, and its entries
  : >"$root/orders"
  rm -f "$root/issue"
  echo "${1:-}" >"$root/open"
  bash "$configs/mutants.sh" "$root/found" >/dev/null || echo "code $?"
  cat "$root/orders"
  [ ! -f "$root/issue" ] || grep -e '^[#-]' -e ' more stand in ' "$root/issue"
}
name() { printf '%s@%s' "$1" "$(tr -d '[:space:]' <<<"$2" | sha256sum | cut -c1-6)"; }
title='Changes that no test notices'
a=$(name a.go:f:CONDITIONALS_BOUNDARY 'func f(n int) bool { return n > 1 }')
b=$(name tool/b.go:ARITHMETIC_BASE 'var room = 2 * 3')
entry_a="### a.go
- [Line 3, column 5](https://s/o/r/blob/c1/a.go#L3), conditionals-boundary \`$a\`"
entry_b="### tool/b.go
- [Line 3, column 5](https://s/o/r/blob/c1/tool/b.go#L3), arithmetic-base \`$b\`"
one_more='1 more stand in an earlier issue, which somebody closed because they make no difference.'

echo '[]' >"$root/closed"
both="opened $title
badge 33.3%
$entry_a
$entry_b"
is 'each place has a name' "$(look)" "$both"
body=$(cat "$root/issue")
closed cplieger "$title" "$entry_b"
is 'what stands in an issue that a person closed is left out, and counts no more' "$(look)" "opened $title
badge 50%
$entry_a
$one_more"
is 'in an open issue too' "$(look 7)" "commented
badge 50%
$entry_a
$one_more"
closed 'github-actions[bot]' "$title" "$body"
is 'not when the look closed it itself' "$(look)" "$both"
closed cplieger 'Broken links' "$body"
is 'nor in an issue on something else' "$(look)" "$both"
closed cplieger "$title" "$body"
is 'nothing else is left: no issue' "$(look)" 'badge 100%'
is 'nothing else is left: an open one closes' "$(look 7)" 'closed
badge 100%'
program 'var  room  =  2 * 3'
is 'other spaces are the same line' "$(look)" 'badge 100%'
program 'var room = 4 * 3'
is 'another line is another place' "$(look | grep -c "arithmetic-base \`$(name tool/b.go:ARITHMETIC_BASE 'var room = 4 * 3')\`")" 1
printf 'package main\n\nvar more = 1 * 1\n\nvar room = 2 * 3\n' >tool/b.go
report tool '[["b.go:ARITHMETIC_BASE#1", "ARITHMETIC_BASE", "KILLED", 3], ["b.go:ARITHMETIC_BASE#2", "ARITHMETIC_BASE", "LIVED", 5]]' >"$root/found/1.json"
is 'a line that has moved, behind another of its kind, keeps its name' "$(look)" 'badge 100%'
printf 'package main\n\nvar room = 2 * 3\n\nvar room = 2 * 3\n' >tool/b.go
report tool '[["b.go:ARITHMETIC_BASE#1", "ARITHMETIC_BASE", "LIVED", 3], ["b.go:ARITHMETIC_BASE#2", "ARITHMETIC_BASE", "LIVED", 5]]' >"$root/found/1.json"
is 'the second of two equal lines has a name of its own' "$(look | grep -o "\`tool/b.go.*")" "\`$b#2\`"

[ "$failures" = 0 ] || { echo "$failures failed" && exit 1; }
