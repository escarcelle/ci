#!/usr/bin/env bash
# offers.sh <package.tgz>: does the packed npm package in the current folder work for somebody
# who installs it? Our packages are TypeScript as it was written, so whoever uses one compiles
# it. It has to hold exactly the files that what it offers needs, and to name each package they
# come from. A test helper among them has broken builds elsewhere.
set -euo pipefail
work=$(mktemp -d)
tar -tzf "$1" | sed 's|^package/||' | { grep '\.ts$' || true; } | LC_ALL=C sort >"$work/packed"
# An address with a star offers every packed file it fits.
jq -r '.exports // {} | .. | strings | ltrimstr("./") | select(endswith(".ts"))' package.json | while read -r file; do
  case $file in
    *'*'*) grep -Ex -- "$(sed 's/[][\.()+?{}|^$]/\\&/g; s/\*/.*/g' <<<"$file")" "$work/packed" || true ;;
    *) echo "$file" ;;
  esac
done | LC_ALL=C sort -u >"$work/offered"
[ -s "$work/offered" ] || exit 0

jq -Rn --arg here "$PWD" '{extends: "\($here)/tsconfig.json", compilerOptions: {noEmit: true, types: []}, include: [], exclude: [], files: [inputs | "\($here)/\(.)"]}' \
  "$work/offered" >"$work/tsconfig.json"
node_modules/.bin/tsc -p "$work/tsconfig.json" --listFiles >"$work/said" || {
  grep 'error TS' "$work/said" || cat "$work/said"
  echo '::error file=package.json::What this package offers does not compile for somebody who installs only it and the packages it names'
  exit 1
}

bad=0
wrong() { # <what is wrong>: with the names on standard input
  local names
  names=$(cat)
  [ -z "$names" ] || {
    echo "::error file=package.json::$1: $(paste -sd' ' <<<"$names")"
    bad=1
  }
}
grep -vF /node_modules/ "$work/said" | awk -v here="$PWD/" 'index($0, here) == 1 && /\.ts$/ { print substr($0, length(here) + 1) }' | LC_ALL=C sort -u >"$work/needed"
wrong 'These files are packed, and nothing it offers needs them. Leave them out by "files"' < <(LC_ALL=C comm -13 "$work/needed" "$work/packed")
wrong 'These files are needed and not packed' < <(LC_ALL=C comm -23 "$work/needed" "$work/packed")
wrong 'It uses these packages and names them neither in dependencies nor in peerDependencies' < <(
  sed -nE 's#.*/node_modules/((@[^/]+/)?[^/]+)/.*#\1#p' "$work/said" | sort -u \
    | grep -vxFf <(jq -r '.name, ((.dependencies // {}) + (.peerDependencies // {}) | keys[])' package.json) | grep -vE '^(typescript|@typescript/.*)$' || true
)
exit "$bad"
