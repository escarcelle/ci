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

# A package that goes out together with another of this repository names it as 0.0.0, and asks
# for the number of that one. It is sent after all that do not, so nobody gets it alone.
siblings=$(jq 'map({(.name): .version}) | add' <<<"$PACKAGES")
in_turn() {
  while IFS=$'\t' read -r dir rest; do
    asks=$(tar -xzOf "$from/$dir/package.tgz" package/package.json | jq '[.dependencies, .peerDependencies, .optionalDependencies | objects | .[] | select(. == "0.0.0")] | length > 0')
    printf '%s\t%s\t%s\n' "$asks" "$dir" "$rest"
  done < <(jq -r '.[] | [.dir, .name, .version, .tag] | @tsv' <<<"$PACKAGES") | sort -s -k1,1 | cut -f2-
}
in_turn >"$work/turn"
sent=()
while IFS=$'\t' read -r dir name version tag; do
  address=${name/\//%2f}
  file=$(tr / - <<<"${name#@}")-$version.tgz
  case $(ask "$address/$version") in
    200)
      commit=$(jq -r .gitHead "$work/answer")
      [ "$commit" = "$GITHUB_SHA" ] || {
        echo "::error::$name $version is on npm already, made from another commit ($commit)"
        exit 1
      }
      echo "$name $version is on npm already"
      sum=$(jq -r .dist.integrity "$work/answer")
      curl -sS --fail --retry 7 --retry-max-time 150 --retry-all-errors -o "$file" "$(jq -r .dist.tarball "$work/answer")"
      [ "sha512-$(openssl dgst -sha512 -binary "$file" | base64 -w0)" = "$sum" ] || {
        echo "::error::The file npm has of $name $version is not the one it was given"
        exit 1
      }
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
      echo "::$([ "$tag" = dev ] && echo warning || echo error) title=Not on npm::$name does not exist there yet. An owner makes it once by hand, see 'The first version of an npm package' in the README of escarcelle/ci"
      [ "$tag" = dev ] || exit 1
      siblings=$(jq --arg name "$name" 'del(.[$name])' <<<"$siblings")
      continue
      ;;
    *)
      echo "::error::npm does not say whether it has $name: $(head -c 300 "$work/answer")"
      exit 1
      ;;
  esac
  # It was packed where tools of others run. A link in it could lead this job to write
  # somewhere else, and its package.json could name another package or another registry.
  packed=$from/$dir/package.tgz
  tar -tvzf "$packed" >"$work/list"
  if grep -v '^-' "$work/list"; then
    echo "::error::The package made of $name holds something other than files"
    exit 1
  fi
  rm -rf "$work/in"
  mkdir "$work/in"
  tar -xzf "$packed" -C "$work/in" package
  [ "$(jq -r .name "$work/in/package/package.json")" = "$name" ] || {
    echo "::error::The package made of $name has another name"
    exit 1
  }
  jq --arg version "$version" --arg commit "$GITHUB_SHA" --argjson siblings "$siblings" '
    del(.publishConfig, .tag) | .version = $version | .gitHead = $commit
    | (.dependencies, .peerDependencies, .optionalDependencies | objects) |= with_entries(
      if .value == "0.0.0" then .value = ($siblings[.key] // error("\(.key | @json) 0.0.0 does not go out with it")) else . end)' \
    "$work/in/package/package.json" >"$work/numbered" || {
      echo "::$([ "$tag" = dev ] && echo warning || echo error) title=Left out::$name asks for a package 0.0.0 that this run does not send, so nobody could install it"
      [ "$tag" = dev ] || exit 1
      continue
    }
  mv "$work/numbered" "$work/in/package/package.json"
  tar -C "$work/in" --sort=name --owner=0 --group=0 --numeric-owner --mtime=1985-10-26T08:15Z -czf "$file" package
  npm publish "./$file" --registry "$registry" --access public --tag "$tag" --ignore-scripts </dev/null
  sent+=("$address/$version")
done <"$work/turn"

# npm looks through a new version before it shows it, for up to eight minutes on 2 January 2027.
# Until then the next run, which waits for this one, would take it for missing.
end=$((SECONDS + ${PATIENCE:-900}))
for address in "${sent[@]}"; do
  until [ "$(curl -s --max-time 20 -o /dev/null -w '%{http_code}' "$registry/$address")" = 200 ]; do
    [ "$SECONDS" -lt "$end" ] || {
      echo "::warning title=Not seen on npm yet::npm took ${sent[*]} and does not show all of it yet"
      exit 0
    }
    sleep 10
  done
done
