#!/usr/bin/env bash
# Tests configs/number.sh against a docker and a gh that only answer what a file says and write
# down how they were called.
set -uo pipefail
configs=$(cd -- "$(dirname -- "$0")/../../configs" && pwd)
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
failures=0
is() { # is <label> <what came> <what has to come>
  if [ "$2" = "$3" ]; then printf '  PASS  %s\n' "$1"; else
    printf '  FAIL  %s\n%s\n  not\n%s\n' "$1" "$2" "$3"
    failures=$((failures + 1))
  fi
}

mkdir "$root/bin"
cat >"$root/bin/docker" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  'buildx imagetools inspect r/app@sha256:'*) cat "$ROOT/${4#r/app@sha256:}.json" ;;
  'buildx build '*)
    cat >"$ROOT/dockerfile"
    if [ -s "$ROOT/refusals" ]; then
      sed -i 1d "$ROOT/refusals"
      exit 1
    fi
    printf '%s\n' "$@" >"$ROOT/args"
    while [ "$1" != --metadata-file ]; do shift; done
    cp "$ROOT/metadata.json" "$2"
    ;;
  *) exit 9 ;;
esac
STUB
cat >"$root/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ "$*" = 'api repos/o/app' ] && cat "$ROOT/repo.json"
STUB
printf '#!/bin/sh\n' >"$root/bin/sleep"
chmod +x "$root/bin/"*
export PATH=$root/bin:$PATH ROOT=$root GITHUB_REPOSITORY=o/app GITHUB_SHA=0123456789abcdef SCANNER=s:1 TMPDIR=$root
image() { # image <layer> [<licence in the Dockerfile>]
  jq -n --arg layer "$1" --arg license "${2-}" '{rootfs: {diff_ids: [$layer | select(. != "")]}, config: (if $license == "" then {} else {Labels: {"org.opencontainers.image.licenses": $license}} end)}
    | {"linux/amd64": ., "linux/arm64": .}'
}
repository() { printf '{"name": "app", "description": "It'"'"'s \\"an\\" app", "html_url": "https://github.com/o/app", "license": %s}' "$1" >"$root/repo.json"; }
number() { bash "$configs/number.sh" r/app sha256:tested v1.2.0 2>"$root/err" && echo "code 0" || echo "code $?"; }
license() { sed -n 's/^--label=org.opencontainers.image.licenses=//p' "$root/args"; }

echo '{"containerimage.digest": "sha256:final"}' >"$root/metadata.json"
image a >"$root/tested.json"
image a >"$root/final.json"
repository '{"spdx_id": "GPL-3.0"}'
is 'it prints the new digest' "$(number)" $'sha256:final\ncode 0'
is 'the version is put on the tested image' "$(cat "$root/dockerfile")" $'FROM r/app@sha256:tested\nENV BUILD_VERSION=v1.2.0'
is 'the labels say what it is' "$(grep '^--label' "$root/args" | grep -v created | cut -d. -f4-)" 'title=app
description=It'"'"'s "an" app
url=https://github.com/o/app
source=https://github.com/o/app
licenses=GPL-3.0-or-later
version=v1.2.0
revision=0123456789abcdef'
echo 1 >"$root/refusals"
is 'a push refused once is sent again' "$(number)" $'sha256:final\ncode 0'
printf '1\n2\n3\n' >"$root/refusals"
is 'refused three times, it fails' "$(number)" 'code 1'
repository '{"spdx_id": "MIT"}'
is 'another licence stays as it is' "$(number >/dev/null && license)" MIT
repository null
is 'no licence, no label' "$(number >/dev/null && license)" ''
image a 'MIT AND OFL-1.1' >"$root/tested.json"
is 'the Dockerfile may say the licence' "$(number >/dev/null && license)" 'MIT AND OFL-1.1'

image b >"$root/final.json"
is 'another layer is refused' "$(number)" 'code 1'
is 'and it says why' "$(grep -c 'more than its version from sha256:tested' "$root/err")" 1
image a | jq 'map_values(.config.User = "root")' >"$root/final.json"
is 'another user is refused' "$(number)" 'code 1'
image a | jq 'map_values(.config.Env = ["BUILD_VERSION=v1.2.0"])' >"$root/final.json"
is 'the version itself is no difference' "$(number | tail -1)" 'code 0'
image '' >"$root/final.json"
is 'an image without layers is no answer' "$(number)" 'code 5'
image a >"$root/final.json"
echo '{}' >"$root/metadata.json"
is 'no digest, no version' "$(number)" 'code 1'
rm "$root/repo.json"
is 'no answer from GitHub, no version' "$(number)" 'code 1'

[ "$failures" = 0 ] || { echo "$failures failed" && exit 1; }
