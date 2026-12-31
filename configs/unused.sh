#!/usr/bin/env bash
# unused.sh <version> <folder> <temporary folder>: looks for code that nobody uses, with deadset,
# in a Go module or, at the top, also in the web packages below it. The folder may have a
# deadset.json and a deadset-ignore.json. deadset reads installed modules and packages alone, so
# they are fetched first.
set -euo pipefail
version=$1 folder=$2 temp=$3
kind=library
[ ! -f "$folder/Dockerfile" ] || kind=application
# shellcheck source=/dev/null
. "$(dirname "${BASH_SOURCE[0]}")/again.sh"
cd "$folder"

# A Go module below the top looks at its own Go alone. A folder without a go.mod leaves the
# Go modules below it to themselves.
languages=null
[ "$folder" = . ] || languages='["go"]'
central=$temp/central.json
plan() {
  jq -n --arg kind "$kind" --argjson languages "$languages" '{target: {$kind}} + if $languages then {analysis: {$languages}} else {} end' >"$central"
  deadset print-languages --target=. --central="$central" >"$temp/languages.json" 2>"$temp/why" && return
  grep -q '^setup failure: no-program: ' "$temp/why" || { cat "$temp/why" >&2 && exit 1; }
  echo 'There is no program here'
  exit 0
}
reads() { jq -e --arg language "$1" 'any(.languages[]; .language == $language)' "$temp/languages.json" >/dev/null; }
plan
if [ ! -f go.mod ] && reads go; then
  languages=$(jq -c '[.languages[].language | select(. != "go")]' "$temp/languages.json")
  [ "$languages" != '[]' ] || exit 0
  plan
fi

if reads go; then
  git ls-files -- ':(glob)**/go.mod' ':(exclude,glob)**/testdata/**' | while read -r mod; do
    (cd "$(dirname "$mod")" && again go mod download)
  done
fi
if reads ts; then
  # The part that reads TypeScript lies in the same repository, and has to be of the same version.
  again git -c advice.detachedHead=false clone -q --depth 1 --branch "$version" https://github.com/cplieger/deadset.git "$temp/deadset"
  (
    cd "$temp/deadset/internal/frontends/js/npm"
    again npm ci --ignore-scripts --no-audit --no-fund
    npm version --no-git-tag-version "${version#v}"
    npm pack --loglevel=warn --pack-destination "$temp"
    again npm install --global --ignore-scripts --no-audit --no-fund "$temp"/*.tgz
  ) >/dev/null
  git ls-files -- ':(glob)**/package-lock.json' ':(exclude,glob)**/testdata/**' ':(exclude,glob)**/fixtures/**' | while read -r lock; do
    (cd "$(dirname "$lock")" && again npm ci --ignore-scripts --allow-git=none --no-audit --no-fund >/dev/null)
  done
fi

code=0
deadset analyze --target=. --central="$central" --formats=text --exit-code=on || code=$?
case $code in
  0) ;;
  1) echo '::error::Nobody uses this code, or a note about it fits nothing any more. Delete it, use it, or say in a comment why it stays: deadset:ignore <code> -- <reason>' ;;
  *) echo "::error::deadset gave no answer ($code), so nothing was checked. The reason stands above" ;;
esac
exit "$code"
