#!/usr/bin/env bash
# Tests configs/propose.sh with a repository in a folder and a gh that keeps one issue in a file.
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
text() { while [ "$1" != --body-file ]; do shift; done; cat "$2"; }
case "$*" in
  'issue list'*) if [ -f "$ROOT/issue" ]; then jq -n --rawfile body "$ROOT/issue" '[{number: 7, title: "New data from outside", $body}]'; else echo '[]'; fi ;;
  'issue create'*) echo opened >>"$ROOT/orders" && text "$@" >"$ROOT/issue" ;;
  'issue edit'*) text "$@" >"$ROOT/issue" ;;
  'issue comment'*) echo said >>"$ROOT/orders" ;;
  'issue close'*) echo closed >>"$ROOT/orders" && rm "$ROOT/issue" ;;
  *) exit 9 ;;
esac
STUB
chmod +x "$root/bin/gh"
export PATH=$root/bin:$PATH ROOT=$root RUN=https://run GITHUB_SERVER_URL=https://s GITHUB_REPOSITORY=o/r GITHUB_REF_NAME=dev GITHUB_STEP_SUMMARY=$root/summary PATHS=$'data/a.txt\nb.txt'
g() { git -c user.name=a -c user.email=a@b "$@"; }
git init -q --bare -b dev "$root/remote" && git clone -q "$root/remote" "$root/seed" 2>/dev/null && cd "$root/seed" || exit 1
mkdir data && echo old >data/a.txt && git add . && g commit -q -m x && git push -q origin HEAD:dev
p=$root/proposal
propose() { # propose <number of the run> <changes> [<title>]: runs it, and says how it ended and what it ordered
  rm -rf "$root/clone" && git clone -q -b dev "$root/remote" "$root/clone"
  : >"$root/orders"
  : >"$root/summary"
  echo "{\"changes\": $2}" >"$p/proposal.json" && echo "${3:-feat(data): new names}" >"$p/title"
  (cd "$root/clone" && GITHUB_RUN_NUMBER=$1 bash "$configs/propose.sh" "$p") >"$root/said" 2>&1
  echo "$? $(paste -sd' ' "$root/orders")"
}
branches() { git -C "$root/remote" branch --format='%(refname:short)' | paste -sd' '; }
mkdir -p "$p/files/data" && echo new >"$p/files/data/a.txt" && printf 'Thanks to @somebody.\nCloses #12\n' >"$p/body.md"

is 'nothing new' "$(propose 1 '[]') $(branches)" '0  dev'
is 'new data is a branch and no issue' "$(propose 2 '["data/a.txt"]') $(branches)" '0  data/refresh-2 dev'
is 'with the new content' "$(git -C "$root/remote" show data/refresh-2:data/a.txt)" new
is 'and nothing of the text that came with it' "$(git -C "$root/remote" log -1 --format=%B data/refresh-2)" $'feat(data): new names\n\nMade by https://run.'
# shellcheck disable=SC2016 # Markdown
is 'the run says what is new, as code' "$(cat "$root/summary")" 'data/refresh-2: `Thanks to @somebody. Closes #12`'
is 'the same again changes nothing' "$(propose 3 '["data/a.txt"]') $(branches)" '0  data/refresh-2 dev'
git -C "$root/seed" switch -q dev && echo 1 >"$root/seed/else.txt" && git -C "$root/seed" add else.txt && g -C "$root/seed" commit -q -m y && git -C "$root/seed" push -q origin dev
is 'also when something else was merged since' "$(propose 4 '["data/a.txt"]') $(branches)" '0  data/refresh-2 dev'
echo newest >"$p/files/data/a.txt"
is 'other data takes its place' "$(propose 5 '["data/a.txt"]') $(branches)" '0  data/refresh-5 dev'
g -C "$root/seed" fetch -q && git -C "$root/seed" switch -q data/refresh-5 && g -C "$root/seed" commit -q --allow-empty -m 'by hand' && git -C "$root/seed" push -q origin data/refresh-5
echo last >"$p/files/data/a.txt"
is 'but not of one that somebody worked on' "$(propose 6 '["data/a.txt"]') $(branches)" '0  data/refresh-5 data/refresh-6 dev'
git -C "$root/remote" branch -q -D data/refresh-5
printf 'a \xff @b\n' >"$p/body.md"
propose 6 '["data/a.txt"]' >/dev/null
# shellcheck disable=SC2016 # Markdown
is 'a byte that is no text does not end the marks' "$(LC_ALL=C grep -c $'`a \xff @b`$' "$root/summary")" 1
cat >"$p/notices.json" <<'JSON'
[{"title": "A rule `x` of @them", "body": "See #3\nhttps://evil", "upstream": "Some/One", "from": "0123456789012345678901234567890123456789", "to": "9876543210987654321098765432109876543210"},
 {"title": "Another", "body": "y", "upstream": "Some/One/../../x", "from": "0123456789012345678901234567890123456789", "to": "9876543210987654321098765432109876543210"}]
JSON
is 'something to look at is an issue' "$(propose 7 '[]') $(branches)" '0 opened dev'
# shellcheck disable=SC2016 # Markdown
is 'as code, so that it is no link and no message' "$(head -1 "$root/issue")" "- To look at: \`A rule 'x' of @them\`. \`See #3 https://evil\` The change: https://github.com/Some/One/compare/0123456789012345678901234567890123456789...9876543210987654321098765432109876543210"
# shellcheck disable=SC2016 # Markdown
is 'and a link only to a repository' "$(sed -n 2p "$root/issue")" '- To look at: `Another`. `y`'
rm "$p/notices.json"
is 'and the issue closes when nothing is left' "$(propose 8 '[]')" '0 closed'
echo y >"$p/files/c.txt"
is 'another file is refused' "$(propose 9 '["c.txt"]') $(branches)" '1  dev'
is 'also one that leads out of the folder' "$(propose 10 '["../b.txt"]') $(branches)" '1  dev'
# shellcheck disable=SC2016 # it must not run
is 'and a title that would do something in a shell' "$(propose 11 '["data/a.txt"]' 'feat: $(touch x)') $(branches)" '1  dev'
is 'and one without content' "$(propose 12 '["b.txt"]') $(branches)" '1  dev'
ln -s /proc/self/environ "$p/files/b.txt"
is 'and a link to somewhere else' "$(propose 13 '["b.txt"]') $(branches)" '1  dev'

[ "$failures" = 0 ] || { echo "$failures failed" && exit 1; }
