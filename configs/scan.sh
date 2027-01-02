# shellcheck shell=bash
# Functions that look into an image on this machine. TRIVY names the program.
# shellcheck source=/dev/null
. "$(dirname "${BASH_SOURCE[0]}")/again.sh"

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

# What the files in this folder set up in a way known to be weak, such as a Dockerfile. Left out are
# a program that runs as root (DS-0002), which some have to, and an image without a HEALTHCHECK
# (DS-0026), which a compose file may have instead.
weak() { # [<option of Trivy>...]
  printf 'DS-0002\nDS-0026\n' >"$RUNNER_TEMP/known" \
    && docker run --rm -v "$PWD:/here:ro" -v "$RUNNER_TEMP/known:/known:ro" -v "$RUNNER_TEMP/trivy:/root/.cache" "$TRIVY" \
      fs --quiet --ignorefile /known --scanners misconfig "$@" /here
}

# Serious holes that an update of their part closes: "CVE-2026-1 libcrypto3".
holes() { # <image>
  trivy --scanners vuln --ignore-unfixed --severity HIGH,CRITICAL --format json "$1" \
    | jq -r '[.Results[]?.Vulnerabilities[]? | "\(.VulnerabilityID) \(.PkgName)"] | unique[]' | LC_ALL=C sort
}

# Serious holes of the first image that are nowhere in the second, not even as one
# of a lower level or one that nobody has repaired yet.
closed() { # <image before> <image now>
  holes "$1" >"$RUNNER_TEMP/before"
  trivy --skip-db-update --scanners vuln --format json "$2" \
    | jq -r '[.Results[]?.Vulnerabilities[]?.VulnerabilityID] | unique[]' >"$RUNNER_TEMP/still"
  awk 'FILENAME == ARGV[1] { still[$1]; next } !($1 in still)' "$RUNNER_TEMP/still" "$RUNNER_TEMP/before"
}

# What the image is made of, without the repository's own code: "musl 1.2.6-r7".
parts() { # <image>
  trivy --format cyclonedx "$1" \
    | jq -r --arg own "github.com/$GITHUB_REPOSITORY" '[.components[]? | select(.purl and .version and .name != $own) | "\(.name) \(.version)"] | unique[]' | LC_ALL=C sort
}
