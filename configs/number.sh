#!/usr/bin/env bash
# number.sh <image> <digest> <version>: makes the image that is published from the one that was
# tested, and prints its digest. It adds the version (BUILD_VERSION) and the labels that GitHub
# and Renovate read, and no layer. SCANNER lists its parts.
set -euo pipefail
image=$1 tested=$2
export VERSION=$3

inspect() { docker buildx imagetools inspect "$image@$1" --format '{{json .Image}}'; }
rest() { jq -ceS 'map_values([.config, .rootfs.diff_ids] | if .[1] | length > 0 then del(.[0].Env, .[0].Labels) else error("no layers") end)'; }
before=$(inspect "$tested")

# A Dockerfile says the licence itself when the image holds more than the repository's own.
license=$(jq -r 'first(.[]).config.Labels."org.opencontainers.image.licenses" // ""' <<<"$before")
labels=$(gh api "repos/$GITHUB_REPOSITORY" | jq -r --arg license "$license" '
  (.license.spdx_id // "" | if test("GPL-") then "\(.)-or-later" elif . == "NOASSERTION" then "" else . end) as $own
  | {title: .name, description, url: .html_url, source: .html_url, licenses: (if $license == "" then $own else $license end),
     version: env.VERSION, revision: env.GITHUB_SHA, created: (now | todate)}
  | to_entries[] | select(.value != null and .value != "") | "--label=org.opencontainers.image.\(.key)=\(.value)"')
readarray -t labels <<<"$labels"

result=$(mktemp)
number() {
  printf 'FROM %s\nENV BUILD_VERSION=%s\n' "$image@$tested" "$VERSION" \
    | docker buildx build --platform linux/amd64,linux/arm64 --sbom="generator=$SCANNER" --provenance=mode=max --metadata-file "$result" \
      "${labels[@]}" --tag "$image:numbered" --push - >&2
}
# GitHub's registry refuses a push now and then ("denied") and takes the same one a little later.
number || { sleep 20 && number; }
digest=$(jq -er '."containerimage.digest"' "$result")

was=$(rest <<<"$before")
now=$(inspect "$digest" | rest)
if [ "$was" != "$now" ]; then
  echo "::error::$image@$digest differs in more than its version from $tested, which was tested" >&2
  exit 1
fi
echo "$digest"
