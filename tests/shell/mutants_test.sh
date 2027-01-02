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

mkdir -p "$root/bin" "$root/found"
cat >"$root/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  'api --paginate -X GET repos/o/r/issues -f state=closed -f creator=github-actions[bot] '*) jq -r "${@: -1}" "$ROOT/closed" ;;
  'issue list'*) jq -r "${@: -1}" "$ROOT/open" ;;
  'issue view 7'*) cat "$ROOT/issue" 2>/dev/null || true ;;
  'issue edit 7 --body-file'*) cp "${@: -1}" "$ROOT/issue" ;;
  'issue comment 7'*) echo commented >>"$ROOT/orders" ;;
  'issue close '*) echo "closed $3" >>"$ROOT/orders" ;;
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
report() { # report <dir> <its changes, each [id, type, status, line, text]>
  jq -nc --arg dir "$1" --argjson all "$2" '{$dir, files: [{mutations: [$all[] | {id: .[0], type: .[1], status: .[2], line: .[3], column: 5, text: .[4]}]}]}'
}
report . '[["a.go:f:CONDITIONALS_BOUNDARY#1", "CONDITIONALS_BOUNDARY", "LIVED", 3, "// f\nreturn n > 1"],
  ["a.go:f:CONDITIONALS_NEGATION#1", "CONDITIONALS_NEGATION", "KILLED", 3, "// f\nreturn n > 1"]]' >"$root/found/0.json"
tool() { # tool [<status>] [<text>]
  report tool "[[\"b.go:ARITHMETIC_BASE#1\", \"ARITHMETIC_BASE\", \"${1:-LIVED}\", 4, \"${2:-const (\nroom = 2 * 3}\"]]" >"$root/found/1.json"
}
tool
closed() { # closed <as what> <title> <body>
  jq -n --arg as "$1" --arg title "$2" --arg body "$3" '[{$title, $body, state_reason: $as}]' >"$root/closed"
}
look() { # look [<number of an open issue>...]: what becomes of the issues, and the entries
  : >"$root/orders"
  rm -f "$root/issue"
  printf '%s\n' "$@" | jq -Rn --arg title "$title" '[inputs | select(. != "") | {number: tonumber, $title}]' >"$root/open"
  bash "$configs/mutants.sh" "$root/found" >/dev/null || echo "code $?"
  cat "$root/orders"
  [ ! -f "$root/issue" ] || grep -e '^[#-]' -e ' more stand in ' "$root/issue"
}
name() { printf '%s@%s' "$1" "$(printf %s "$2" | sha256sum | cut -c1-6)"; }
title='Changes that no test notices'
a=$(name a.go:f:CONDITIONALS_BOUNDARY '// f return n > 1')
b=$(name tool/b.go:ARITHMETIC_BASE 'const ( room = 2 * 3')
entry_a="### a.go
- [Line 3, column 5](https://s/o/r/blob/c1/a.go#L3), conditionals-boundary \`$a\`"
entry_b="### tool/b.go
- [Line 4, column 5](https://s/o/r/blob/c1/tool/b.go#L4), arithmetic-base \`$b\`"
one_more='1 more stand in an earlier issue, which somebody closed because they make no difference.'

echo '[]' >"$root/closed"
both="opened $title
badge 33.3%
$entry_a
$entry_b"
is 'each place has a name' "$(look)" "$both"
body=$(cat "$root/issue")
closed not_planned "$title" "$entry_b"
is 'what somebody settled is left out, and counts no more' "$(look)" "opened $title
badge 50%
$entry_a
$one_more"
is 'from an open issue too' "$(look 7)" "commented
badge 50%
$entry_a
$one_more"
is 'an older issue that was opened again goes on in the newest' "$(look 7 5 3 | head -2)" 'closed 5
closed 3'
closed completed "$title" "$body"
is 'not when the look or a merge closed it' "$(look)" "$both"
closed not_planned 'Broken links' "$body"
is 'nor in an issue on something else' "$(look)" "$both"
closed not_planned "$title" "$body
This is not all yet: it takes several nights, and the next one goes on."
is 'nor before the end of a round' "$(look)" "$both"
jq -c '. + {more: true}' "$root/found/0.json" >"$root/s" && mv "$root/s" "$root/found/0.json"
look >/dev/null
is 'which it says at the top, where a long list is not cut off' "$(sed -n 3p "$root/issue")" 'This is not all yet: it takes several nights, and the next one goes on.'
is 'and it does not ask to be closed then' "$(grep -c 'as not planned' "$root/issue")" 0
jq -c 'del(.more)' "$root/found/0.json" >"$root/s" && mv "$root/s" "$root/found/0.json"
closed not_planned "$title" "I wrote \`$b\` here."
is 'nor by a name that is no entry' "$(look)" "$both"

closed not_planned "$title" "$body"
is 'nothing else is left: no issue' "$(look)" 'badge 100%'
is 'nothing else is left: an open one closes' "$(look 7)" 'closed 7
badge 100%'
for status in FLAKY 'NOT COVERED'; do
  tool "$status"
  is "$status is settled in the same way" "$(look)" 'badge 100%'
done
closed not_planned "$title" "$entry_b"
tool KILLED
is 'what a test notices by now counts as noticed' "$(look | sed -n 2p)" 'badge 66.6%'
closed not_planned "$title" "$body"
tool LIVED 'const (\nroom  =  2 * 3'
is 'other spaces are the same line' "$(look)" 'badge 100%'
tool LIVED 'const (\nroom=2 * 3'
is 'but for one that was not there' "$(look | grep -c '^- .*tool/b.go')" 1
tool LIVED 'const (\nroom = 4 * 3'
is 'another line is another place' "$(look | tail -2 | head -1)" "- [Line 4, column 5](https://s/o/r/blob/c1/tool/b.go#L4), arithmetic-base \`$(name tool/b.go:ARITHMETIC_BASE 'const ( room = 4 * 3')\`"
tool LIVED 'var (\nroom = 2 * 3'
is 'and so is one below another line' "$(look | grep -c '^- .*tool/b.go')" 1
report tool '[["b.go:ARITHMETIC_BASE#2", "ARITHMETIC_BASE", "LIVED", 9, "const (\nroom = 2 * 3"], ["b.go:ARITHMETIC_BASE#1", "ARITHMETIC_BASE", "KILLED", 4, "one\n1 * 1"]]' >"$root/found/1.json"
is 'a line that has moved, behind another of its kind, keeps its name' "$(look)" 'badge 100%'
report tool '[["b.go:ARITHMETIC_BASE#2", "ARITHMETIC_BASE", "LIVED", 9, "const (\nroom = 2 * 3"], ["b.go:ARITHMETIC_BASE#1", "ARITHMETIC_BASE", "LIVED", 4, "const (\nroom = 2 * 3"]]' >"$root/found/1.json"
is 'the second of two equal ones has a name of its own' "$(look | grep '^- ')" "- [Line 9, column 5](https://s/o/r/blob/c1/tool/b.go#L9), arithmetic-base \`$b#2\`"

[ "$failures" = 0 ] || { echo "$failures failed" && exit 1; }
