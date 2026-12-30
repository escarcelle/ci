# shellcheck shell=bash
# Functions that look into an image on this machine. TRIVY names the program.

trivy() {
  docker run --rm -v /var/run/docker.sock:/var/run/docker.sock -v "$RUNNER_TEMP/trivy:/root/.cache" "$TRIVY" image --quiet "$@"
}

# Ends with an error when something in this folder is under a licence that would bind
# the code here, such as the GPL. A repository that is under it itself may use it.
licences() {
  ! grep -qE 'GNU (AFFERO )?GENERAL PUBLIC LICENSE' "$GITHUB_WORKSPACE/LICENSE" || return 0
  docker run --rm -w /here -v "$PWD:/here:ro" -v "${GOMODCACHE:-$RUNNER_TEMP}:/root/go/pkg/mod:ro" "$TRIVY" \
    fs --quiet --scanners license --severity HIGH,CRITICAL --exit-code 1 .
}

# Serious holes that an update of their part closes: "CVE-2026-1 libcrypto3".
holes() { # <image>
  trivy --scanners vuln --ignore-unfixed --severity HIGH,CRITICAL --format json "$1" \
    | jq -r '[.Results[]?.Vulnerabilities[]? | "\(.VulnerabilityID) \(.PkgName)"] | unique[]' | LC_ALL=C sort
}

# Serious holes of the first image that the second does not have any more.
closed() { # <image before> <image now>
  docker pull -q "$1" >&2 && docker pull -q "$2" >&2 \
    && holes "$1" >"$RUNNER_TEMP/holes-before" && holes "$2" >"$RUNNER_TEMP/holes-now" \
    && LC_ALL=C comm -23 "$RUNNER_TEMP/holes-before" "$RUNNER_TEMP/holes-now"
}

# What the image is made of, without the repository's own code: "musl 1.2.6-r7".
parts() { # <image>
  trivy --format cyclonedx "$1" \
    | jq -r --arg own "github.com/$GITHUB_REPOSITORY" '[.components[]? | select(.purl and .version and .name != $own) | "\(.name) \(.version)"] | unique[]' | LC_ALL=C sort
}
