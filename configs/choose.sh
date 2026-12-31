#!/usr/bin/env bash
# choose.sh <image> [<digest>]: prints the digest of the image that VERSION is published with. A
# version that has one already keeps it, whatever was built since. Every other gets the tested
# one with its number in it: that of the test version FROM, or the digest that was just built.
set -euo pipefail
image=$1 tested=${2:-}
why=$(mktemp)
ask() { docker buildx imagetools inspect "$image:$name" --format '{{.Manifest.Digest}}' 2>"$why"; }
for name in $VERSION $FROM; do
  # A server of the registry can lack what the others have, so three answers count.
  if found=$(ask || ask || ask); then
    gh attestation verify "oci://$image@$found" --repo "$GITHUB_REPOSITORY" --source-digest "$GITHUB_SHA" \
      --signer-workflow escarcelle/ci/.github/workflows/publish.yaml >&2
    if [ "$name" = "$VERSION" ]; then
      echo "$found"
      exit 0
    fi
    tested=$found
    break
  fi
  grep -qi 'not found' "$why" || {
    cat "$why" >&2
    exit 1
  }
done
bash "$(dirname "$0")/number.sh" "$image" "${tested:?no image was built}" "$VERSION"
