#!/usr/bin/env bash
# programs.sh <version> <folder>: builds each program that .go-programs names, one package of
# the root module on a line, for Linux and the systems in .go-os and for both kinds of machine.
# Beside each lies its checksum, and LICENSES.txt holds the licence texts of all that is in them.
set -euo pipefail
version=$1 out=$2
licences=$(cd "$(dirname "${BASH_SOURCE[0]}")/../licenses" && pwd)
export CGO_ENABLED=0 GOOS GOARCH
texts=$(mktemp -d)
mkdir -p "$out"
grep . .go-programs >"$texts.list" || {
  echo '::error file=.go-programs::It names no program'
  exit 1
}
while read -r package; do
  name=$(basename "$package")
  [ "$name" != . ] || name=$(basename "$GITHUB_REPOSITORY")
  for GOOS in linux $([ ! -f .go-os ] || tr , ' ' <.go-os); do
    for GOARCH in amd64 arm64; do
      file=$name-$GOOS-$GOARCH
      [ "$GOOS" != windows ] || file=$file.exe
      [ ! -e "$out/$file" ] || {
        echo "::error file=.go-programs::Two programs are called $name"
        exit 1
      }
      echo "$file"
      go build -trimpath -buildmode=exe -ldflags "-s -w -X main.version=$version" -o "$out/$file" "$package"
      sh "$licences/collect-licenses.sh" --name "$name" --out "$texts" "$package"
    done
  done
done <"$texts.list"
rm -f "$texts/SOURCE-CODE.txt" # it speaks of images
(cd "$texts" && find . -type f | LC_ALL=C sort | while read -r text; do
  printf '======== %s ========\n\n' "${text#./}"
  cat "$text"
  printf '\n\n'
done) >"$out/LICENSES.txt"
cd "$out"
for file in *; do sha256sum "$file" >"$file.sha256"; done
