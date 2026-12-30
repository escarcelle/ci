# shellcheck shell=bash
# Functions that look into an image on this machine. TRIVY names the program.

trivy() {
  docker run --rm -v /var/run/docker.sock:/var/run/docker.sock -v "$RUNNER_TEMP/trivy:/root/.cache" "$TRIVY" image --quiet "$@"
}

# Serious holes that an update of their part closes: "CVE-2026-1 libcrypto3".
holes() { # <image>
  trivy --scanners vuln --ignore-unfixed --severity HIGH,CRITICAL --format json "$1" \
    | jq -r '[.Results[]?.Vulnerabilities[]? | "\(.VulnerabilityID) \(.PkgName)"] | unique[]' | LC_ALL=C sort
}

# What the image is made of, without the repository's own code: "musl 1.2.6-r7".
parts() { # <image>
  trivy --format cyclonedx "$1" \
    | jq -r --arg own "github.com/$GITHUB_REPOSITORY" '[.components[]? | select(.purl and .version and .name != $own) | "\(.name) \(.version)"] | unique[]' | LC_ALL=C sort
}
