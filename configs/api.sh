#!/usr/bin/env bash
# api.sh: compares what the module in this folder offers to others with its newest stable
# version (gorelease). Who uses the module cannot build any more when something is gone or
# has another form, so that needs a new main version, or a line in api-accept.txt beside the
# go.mod: `<package>: <line of the report>`.
set -euo pipefail
module=$(go list -m)
[ "$(go list -f '{{.Name}}' . 2>/dev/null)" != main ] || {
  echo 'a program, which nobody builds upon'
  exit 0
}
versions=$(GOFLAGS='' go list -m -versions -f '{{range .Versions}}{{println .}}{{end}}' "$module") || {
  echo "::warning::The versions of $module cannot be read, so nothing is compared. In a private repository that is always so."
  exit 0
}
base=$(grep -v -- - <<<"$versions" | tail -1) || true
[ -n "$base" ] || {
  echo "$module has no stable version to compare with"
  exit 0
}
IFS=. read -r major minor _ <<<"$base"
out=$(mktemp -d)
# renovate: datasource=go depName=golang.org/x/exp
V=v0.0.0-20261221221335-b60be12c2001
code=0
GOFLAGS='' go run "golang.org/x/exp/cmd/gorelease@$V" -base="$base" -version="$major.$((minor + 1)).0" >"$out/report" 2>&1 || code=$?
cat "$out/report"
[ "$code" != 0 ] || exit 0
awk '/^# / { package = $2 } /^#/ { broken = /^## incompatible changes/; next } broken && NF { print package ": " $0 }' "$out/report" >"$out/broken"
# Without one it is another fault, such as a package that does not build.
if [ ! -s "$out/broken" ] || grep -qx 'Errors were found in one or more packages\.' "$out/report"; then exit "$code"; fi
touch "$out/accepted"
[ ! -f api-accept.txt ] || cp api-accept.txt "$out/accepted"
if left=$(grep -vxFf "$out/accepted" "$out/broken"); then
  echo "::error::$module takes away or changes what others use since $base. Keep it, begin a new main version, or accept it in api-accept.txt:"
  echo "$left"
  exit 1
fi
echo 'api-accept.txt names each of them'
