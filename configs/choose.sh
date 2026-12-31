#!/usr/bin/env bash
# choose.sh <image> [<digest>]: prints the digest of the image that VERSION is published with. A
# version that has one already keeps it, whatever was built since. Every other gets the tested
# one with its number in it: that of the test version FROM, or the digest that was just built.
# TAGS are the tags that are still to be made, as JSON: an image is named after its tag was made,
# so for a version among them the registry is not asked.
set -euo pipefail
image=$1 tested=${2:-}
# shellcheck source=/dev/null
. "$(dirname "${BASH_SOURCE[0]}")/again.sh"
why=$(mktemp) missing=$(mktemp)
ask() {
  docker buildx imagetools inspect "$image:$name" --format '{{.Manifest.Digest}}' 2>"$why" || {
    ! grep -qi 'not found' "$why" || echo "$name" >>"$missing"
    cat "$why" >&2
    return 1
  }
}
for name in $VERSION $FROM; do
  ! jq -e --arg name "$name" 'any(.[]; . == $name)' <<<"$TAGS" >/dev/null || continue
  : >"$missing"
  if found=$(again ask); then
    again gh attestation verify "oci://$image@$found" --repo "$GITHUB_REPOSITORY" --source-digest "$GITHUB_SHA" \
      --signer-workflow escarcelle/ci/.github/workflows/publish.yaml >&2
    if [ "$name" = "$VERSION" ]; then
      echo "$found"
      exit 0
    fi
    tested=$found
    break
  fi
  # Only when each of the three answers says so, it is not there.
  [ "$(wc -l <"$missing")" = 3 ] || exit 1
done
bash "$(dirname "$0")/number.sh" "$image" "${tested:?no image was built}" "$VERSION"
