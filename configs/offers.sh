#!/usr/bin/env bash
# offers.sh <package.tgz>: does the packed npm package in the current folder work for somebody
# who installs it? Our packages are TypeScript as it was written, so whoever uses one compiles
# it. It has to hold exactly the files that what it offers needs, and to name each package they
# import. A test helper among them has broken builds elsewhere.
set -euo pipefail
work=$(mktemp -d)
jq -e '.exports' package.json >/dev/null || {
  echo '::error file=package.json::It has no "exports", so nobody can tell what it offers'
  exit 1
}
tar -tzf "$1" | sed 's|^package/||' | { grep '\.ts$' || true; } | LC_ALL=C sort >"$work/packed"
# An address with a star offers every packed file it fits.
jq -r '.exports | .. | strings | ltrimstr("./")' package.json | while read -r file; do
  case $file in
    *'*'*) grep -Ex -- "$(sed 's/[][\.()+?{}|^$]/\\&/g; s/\*/.*/g' <<<"$file")" "$work/packed" || true ;;
    *.ts) echo "$file" ;;
  esac
done | LC_ALL=C sort -u >"$work/offered"
[ -s "$work/offered" ] || exit 0

jq -Rn --arg here "$PWD" '{extends: "\($here)/tsconfig.json", compilerOptions: {noEmit: true, types: []}, include: [], exclude: [], files: [inputs | "\($here)/\(.)"]}' \
  "$work/offered" >"$work/tsconfig.json"
node_modules/.bin/tsc -p "$work/tsconfig.json" --explainFiles >"$work/said" || {
  grep 'error TS' "$work/said" || cat "$work/said"
  echo '::error file=package.json::What this package offers does not compile for somebody who installs only it and the packages it names'
  exit 1
}

# The compiler prints each file, and below it, further in, who asked for it.
grep '^[^ ].*\.[cm]*[jt]s$' "$work/said" | sed "s|^$PWD/||" | { grep -v '\(^\|/\)node_modules/' || true; } | LC_ALL=C sort -u >"$work/needed"
sed -nE "s/^ +(Imported via|Type library referenced via) [\"'](.*)[\"'] from file '([^']*)'.*/\3\t\2/p" "$work/said" | sed "s|^$PWD/||" \
  | awk -F'\t' '$1 !~ /(^|\/)node_modules\// && $2 !~ /^[.#\/]/ { split($2, part, "/"); print part[1] ~ /^@/ ? part[1] "/" part[2] : part[1] }' | LC_ALL=C sort -u >"$work/imported"
jq -r '.name, ((.dependencies // {}) + (.peerDependencies // {}) | keys[])' package.json | LC_ALL=C sort -u >"$work/named"

bad=0
wrong() { # <what is wrong>: with the names on standard input
  local names
  names=$(paste -sd' ')
  [ -z "$names" ] || {
    echo "::error file=package.json::$1: $names"
    bad=1
  }
}
wrong 'These files are packed, and nothing it offers needs them. Leave them out by "files"' < <(LC_ALL=C comm -13 "$work/needed" "$work/packed")
wrong 'These files are needed and not packed' < <(LC_ALL=C comm -23 "$work/needed" "$work/packed")
wrong 'It uses these packages and names them neither in dependencies nor in peerDependencies' < <(LC_ALL=C comm -23 "$work/imported" "$work/named")
exit "$bad"
