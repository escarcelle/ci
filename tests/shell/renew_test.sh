#!/usr/bin/env bash
# Tests configs/renew.sh and configs/issue.sh against a gh that keeps one issue in a file and writes down each order.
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
case "$1 $2" in
  'workflow run') echo "build $5" >>"$ROOT/orders" ;;
  'issue list') if [ -f "$ROOT/issue" ]; then jq -n --rawfile body "$ROOT/issue" '[{number: 7, title: "Serious holes in the image that a new build does not close", $body}]'; else echo '[]'; fi ;;
  'issue create') echo opened >>"$ROOT/orders" && text "$@" >"$ROOT/issue" ;;
  'issue edit') echo "changed $3" >>"$ROOT/orders" && text "$@" >"$ROOT/issue" ;;
  'issue comment') printf 'said %s\n' "$(sed 1,2d <<<"$5")" >>"$ROOT/orders" ;;
  'issue close') echo "closed $3" >>"$ROOT/orders" && rm "$ROOT/issue" ;;
  *) exit 9 ;;
esac
STUB
chmod +x "$root/bin/gh"
export PATH=$root/bin:$PATH ROOT=$root RUN=https://run TMPDIR=$root
night() { # night <all is known>: runs it and prints the orders
  : >"$root/orders"
  bash "$configs/renew.sh" "$root/found" "$1" >/dev/null 2>"$root/err" || echo "code $?"
  cat "$root/orders" "$root/err"
  rm -rf "$root/found" && mkdir "$root/found"
}
found() { # found <image and machine> <file> <text>
  mkdir -p "$root/found/image-$1" && printf '%s\n' "$3" >"$root/found/image-$1/$2"
}
mkdir "$root/found"

is 'nothing found, nothing done' "$(night true)" ''
found dev-amd64 branch dev
found dev-arm64 branch dev
found latest-arm64 branch release/1.2
is 'one build for each image, whichever machine wants it' "$(night true)" $'build dev\nbuild release/1.2'

found dev-arm64 stay 'CVE-1 zlib'
is 'a hole that stays is an issue' "$(night true)" opened
# shellcheck disable=SC2016 # the marks are Markdown
is 'it says where the hole is' "$(head -1 "$root/issue")" '- [CVE-1](https://osv.dev/vulnerability/CVE-1) in `zlib`, in `:dev` for arm64'
found dev-arm64 stay 'CVE-1 zlib'
is 'the same hole again says nothing new' "$(night true)" 'changed 7'
found dev-arm64 stay 'CVE-1 zlib'
found latest-amd64 stay 'CVE-2 golang.org/x/net'
is 'another one is said' "$(night true)" $'said - [CVE-2](https://osv.dev/vulnerability/CVE-2) in `golang.org/x/net`, in `:latest` for amd64\nchanged 7'
is 'a night that broke off closes nothing' "$(night false)" 'changed 7'
found dev-arm64 stay 'CVE-3 musl'
is 'half a night only adds' "$(night false)" $'said - [CVE-3](https://osv.dev/vulnerability/CVE-3) in `musl`, in `:dev` for arm64\nchanged 7'
is 'and forgets none' "$(grep -c '^- ' "$root/issue")" 3
is 'a good night closes it' "$(night true)" 'closed 7'
found dev-amd64 branch 'main -f x=y'
is 'no other branch is built' "$(night true)" ''

[ "$failures" = 0 ] || { echo "$failures failed" && exit 1; }
