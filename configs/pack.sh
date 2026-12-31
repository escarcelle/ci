#!/usr/bin/env bash
# pack.sh <new folder>: packs the npm package in the current folder as package.tgz, the way npm
# would publish it. Our licence and each file its package.json offers have to be in it.
set -euo pipefail
to=$1
mkdir -p "$to"
npm pack --pack-destination "$to" >&2
mv "$to"/*.tgz "$to/package.tgz"
tar -tzf "$to/package.tgz" | sed 's|^package/||' >"$to.files"
missing=
while read -r file; do
  pattern=$(sed 's/[][\.()+?{}|^$]/\\&/g; s/\*/.*/g' <<<"${file#./}")
  grep -Exq -- "$pattern" "$to.files" || missing="$missing $file"
done < <(jq -r '"LICENSE", "NOTICE", (.main, .module, .types, .typings, .exports, .bin | .. | strings)' package.json)
rm "$to.files"
[ -z "$missing" ] || {
  echo "::error file=package.json::What npm would publish lacks$missing"
  exit 1
}
