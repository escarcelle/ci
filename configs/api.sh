#!/usr/bin/env bash
# api.sh: compares what the module in this folder offers to others with its newest stable
# version (gorelease). Who uses the module cannot build any more when something is gone or
# has another form, so that needs a new main version, or a line in api-accept.txt beside the
# go.mod: `<package>: <line of the report>`.
set -euo pipefail
module=$(go list -m)
# A program may lie below cmd/, so the image tells it too.
if [ -f Dockerfile ] || [ "$(go list -f '{{.Name}}' . 2>/dev/null)" = main ]; then
  echo 'a program, which nobody builds upon'
  exit 0
fi
versions=$(GOFLAGS='' go list -m -versions -f '{{range .Versions}}{{println .}}{{end}}' "$module") || {
  echo "::warning::The versions of $module cannot be read, so nothing is compared. In a private repository that is always so."
  exit 0
}
branch=${GITHUB_BASE_REF:-${GITHUB_REF_NAME:-}}
[[ $branch != release/* ]] || versions=$(grep "^v${branch##*/}\." <<<"$versions") || true
base=$(grep -v -- - <<<"$versions" | tail -1) || true
[ -n "$base" ] || {
  echo "$module has no stable version to compare with"
  exit 0
}
IFS=. read -r major minor patch <<<"$base"
next=$major.$((minor + 1)).0
accept=api-accept.txt
# A patch adds nothing and breaks nothing.
if [[ $branch == release/* ]]; then
  next=$major.$minor.$((patch + 1))
  accept=/dev/null
fi
out=$(mktemp -d)
# renovate: datasource=go depName=golang.org/x/exp
V=v0.0.0-20261221221335-b60be12c2001
code=0
GOFLAGS='' go run "golang.org/x/exp/cmd/gorelease@$V" -base="$base" -version="$next" >"$out/report" 2>&1 || code=$?
cat "$out/report"
if grep -qE '^## errors in release version|^# diagnostics' "$out/report"; then
  echo '::error::gorelease could not compare every package, see the report'
  exit 1
fi
awk '/^# / { package = $2 } /^#/ { broken = /^## incompatible changes/; next } broken && NF { print package ": " $0 }' "$out/report" >"$out/broken"
[ ! -f "$accept" ] || grep -vE '^(#|$)' "$accept" >"$out/accepted" || true
touch "$out/accepted"
if old=$(grep -vxFf "$out/broken" "$out/accepted"); then
  echo "::warning file=api-accept.txt::These lines name no break any more, so take them out: ${old//$'\n'/, }"
fi
# Below v1.0.0 a break is good. Without one it is good too, or another fault, such as an
# addition in a patch.
[ "$code" != 0 ] && [ -s "$out/broken" ] || exit "$code"
if left=$(grep -vxFf "$out/accepted" "$out/broken"); then
  echo "::error::$module takes away or changes what others use since $base. Keep it, begin a new main version, or accept it in api-accept.txt:"
  echo "$left"
  exit 1
fi
echo 'api-accept.txt names each of them'
