#!/usr/bin/env bash
# npm.sh <folder> <new folder>: gives each package that pack.sh made its number and sends it to
# npm. There is no key: npm asks GitHub which workflow of which repository this is. PACKAGES is
# what citool number names, and <folder>/<its folder>/package.tgz the package. What was sent
# lies in <new folder> afterwards, for the release page.
set -euo pipefail
from=$(cd "$1" && pwd)
mkdir -p "$2"
to=$(cd "$2" && pwd)
cd "$to" # a .npmrc of the repository does not count here
registry=https://registry.npmjs.org
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

ask() { # ask <address>: prints the status, the answer lies in $work/answer
  curl -sS --retry 7 --retry-max-time 150 --retry-all-errors -o "$work/answer" -w '%{http_code}' "$registry/$1"
}

while IFS=$'\t' read -r dir name version tag; do
  address=${name/\//%2f}
  case $(ask "$address/$version") in
    200)
      commit=$(jq -r .gitHead "$work/answer")
      [ "$commit" = "$GITHUB_SHA" ] || {
        echo "::error::$name $version is on npm already, made from another commit ($commit)"
        exit 1
      }
      echo "$name $version is on npm already"
      curl -sS --fail --retry 7 --retry-max-time 150 --retry-all-errors -o "$(tr / - <<<"${name#@}")-$version.tgz" "$(jq -r .dist.tarball "$work/answer")"
      continue
      ;;
    404) ;;
    *)
      echo "::error::npm does not say whether it has $name $version: $(head -c 300 "$work/answer")"
      exit 1
      ;;
  esac
  case $(ask "$address") in
    200) ;;
    404)
      echo "::warning title=Not on npm::$name does not exist there yet. An owner makes it once by hand, see 'The first version of an npm package' in the README of escarcelle/ci"
      continue
      ;;
    *)
      echo "::error::npm does not say whether it has $name: $(head -c 300 "$work/answer")"
      exit 1
      ;;
  esac
  rm -rf "$work/package"
  tar -xzf "$from/$dir/package.tgz" -C "$work"
  jq --arg version "$version" --arg commit "$GITHUB_SHA" '.version = $version | .gitHead = $commit' "$work/package/package.json" >"$work/numbered"
  mv "$work/numbered" "$work/package/package.json"
  file=$(tr / - <<<"${name#@}")-$version.tgz
  tar -C "$work" --sort=name --owner=0 --group=0 --numeric-owner --mtime=1985-10-26T08:15Z -czf "$file" package
  npm publish "./$file" --registry "$registry" --access public --tag "$tag" --ignore-scripts </dev/null
done < <(jq -r '.[] | [.dir, .name, .version, .tag] | @tsv' <<<"$PACKAGES")
