#!/usr/bin/env bash
# renew.sh <folder> <all is known>: reads what the night found in each image, one folder
# image-<name>-<machine> for each, with -<folder> behind it for one in images/. It keeps an issue about the serious holes that a new build
# does not close, and orders one new build for an image that wants one.
set -euo pipefail
known=$2 configs=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
cd "$1"

find . -path './image-*/stay' | while read -r file; do
  name=${file#./image-} name=${name%/stay}
  machine=${name#*-} at=
  case $machine in *-*) at=$(basename "$GITHUB_REPOSITORY")-${machine#*-} ;; esac
  awk -v name="${name%%-*}" -v machine="${machine%%-*}" -v at="$at" \
    '{ printf "- [%s](https://osv.dev/vulnerability/%s) in `%s`, in `%s:%s` for %s\n", $1, $1, $2, at, name, machine }' "$file"
done >"$work/stay"
bash "$configs/issue.sh" 'Serious holes in the image that a new build does not close' "$work/stay" \
  'Each has a repair, but a new build does not bring it, because the part is fixed to a version or comes inside something else, such as a program from another image. Raise it, or wait for whoever ships it.' "$known"

for name in dev latest; do
  find . -path "./image-$name-*/branch" -exec cat {} + | sort -u | sed -nE '/^(dev|release\/[0-9]+\.[0-9]+)$/p' >"$work/branch"
  while read -r branch; do gh workflow run release.yaml --ref "$branch" -f rebuild=true; done <"$work/branch"
done
