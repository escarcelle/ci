#!/usr/bin/env bash
# Tests what configs/mutants.sh makes of the reports of two Go modules, and of the
# repository's own .github/no-difference.txt, against a gh that notes its orders.
# The form of a web package's report is tested in stryker_test.sh.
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

mkdir -p "$root/bin" "$root/repo/.github" "$root/repo/tool" "$root/found"
cat >"$root/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  'issue list'*) echo 7 ;;
  'issue view 7'*) cat "$ROOT/issue" 2>/dev/null || true ;;
  'issue edit 7 --body-file'*) cp "${@: -1}" "$ROOT/issue" ;;
  'issue comment 7'*) echo commented >>"$ROOT/orders" ;;
  'issue close 7'*) echo closed >>"$ROOT/orders" ;;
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
printf 'package main\n\nvar room = 2 * 3\n' >tool/b.go
report() { # report <dir> <places as [id, type, status, line]>
  jq -nc --arg dir "$1" --argjson all "$2" '{$dir, files: [{mutations: [$all[] | {id: .[0], type: .[1], status: .[2], line: .[3], column: 5}]}]}'
}
report . '[["a.go:f:CONDITIONALS_BOUNDARY#1", "CONDITIONALS_BOUNDARY", "LIVED", 3], ["a.go:f:CONDITIONALS_NEGATION#1", "CONDITIONALS_NEGATION", "KILLED", 3]]' >"$root/found/0.json"
report tool '[["b.go:ARITHMETIC_BASE#1", "ARITHMETIC_BASE", "LIVED", 3]]' >"$root/found/1.json"
tell() { # tell <lines of no-difference.txt>: what becomes of the issue, and its entries
  printf '%s' "$1" >.github/no-difference.txt
  : >"$root/orders"
  bash "$configs/mutants.sh" "$root/found" || echo "code $?"
  cat "$root/orders"
  sed -n '/^[#-]/p' "$root/issue"
}
a=a.go:f:CONDITIONALS_BOUNDARY@$(printf 'funcf(nint)bool{returnn>1}' | sha256sum | cut -c1-6)
b=tool/b.go:ARITHMETIC_BASE@$(printf 'varroom=2*3' | sha256sum | cut -c1-6)
entry_a="### a.go
- [Line 3, column 5](https://s/o/r/blob/c1/a.go#L3), conditionals-boundary \`$a\`"
entry_b="### tool/b.go
- [Line 3, column 5](https://s/o/r/blob/c1/tool/b.go#L3), arithmetic-base \`$b\`"

rm -f .github/no-difference.txt
: >"$root/orders"
is 'without the file each place is there' "$(bash "$configs/mutants.sh" "$root/found" && cat "$root/orders" && sed -n '/^[#-]/p' "$root/issue")" \
  "commented
badge 33.3%
$entry_a
$entry_b"
is 'a place with a reason is left out, and counts no more' "$(tell "# why
$b only how much room is set aside
")" "commented
badge 50%
$entry_a"
is 'a place without a reason stays' "$(tell "$b")" "commented
badge 33.3%
$entry_a
$entry_b
### .github/no-difference.txt
- \`$b\` has no reason, so it does not count."
printf 'package main\n\nvar  room  =  2 * 3\n' >tool/b.go
is 'other spaces are the same line' "$(tell "$b room" | grep -c tool/b.go)" 0
printf 'package main\n\nvar more = 1 * 1\n\nvar room = 2 * 3\n' >tool/b.go
cp "$root/found/1.json" "$root/kept"
report tool '[["b.go:ARITHMETIC_BASE#1", "ARITHMETIC_BASE", "KILLED", 3], ["b.go:ARITHMETIC_BASE#2", "ARITHMETIC_BASE", "LIVED", 5]]' >"$root/found/1.json"
is 'a line that has moved, behind another of its kind, keeps its name' "$(tell "$b room" | grep -c tool/b.go)" 0
printf 'package main\n\nvar room = 2 * 3\n\nvar room = 2 * 3\n' >tool/b.go
is 'the second of two equal lines has a name of its own' "$(tell "$b room" | grep -o "\`tool/b.go.*")" "\`$b#2\`
\`$b\` is gone, or a test notices it now. Take its line out."
mv "$root/kept" "$root/found/1.json"
printf 'package main\n\nvar room = 4 * 3\n' >tool/b.go
is 'another line is another place, and the old one goes' "$(tell "$b room" | sed "s/@[0-9a-f]*\`\$/@new\`/" | tail -4)" \
  "### tool/b.go
- [Line 3, column 5](https://s/o/r/blob/c1/tool/b.go#L3), arithmetic-base \`tool/b.go:ARITHMETIC_BASE@new\`
### .github/no-difference.txt
- \`$b\` is gone, or a test notices it now. Take its line out."
printf 'package main\n\nvar room = 2 * 3\n' >tool/b.go
sed -i 's/LIVED/ERRORED/' "$root/found/1.json"
is 'a place without an answer this time is not gone' "$(tell "$b room" | grep -c "$b")" 0
sed -i 's/ERRORED/LIVED/' "$root/found/1.json"
is 'nothing is left: the issue closes' "$(tell "$a the same answer on both sides
$b room" | head -2)" 'closed
badge 100%'

[ "$failures" = 0 ] || { echo "$failures failed" && exit 1; }
