#!/usr/bin/env bash
# try-image.sh <image>, started in the root of a repository: runs the tests the
# repository has for its image.
#   tests/image-smoke.conf  starts the image, waits until it is healthy and then
#                           calls smoke_verify
#   tests/image-test.sh     gets the image as its argument and does all by itself
# Before them it looks at the licence texts in the image, and asks the program its version.
set -eu
image=$1

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

state() { docker inspect --format "$1" "$SMOKE_CONTAINER" 2>/dev/null || echo gone; }

wait_healthy() {
  local until=$((SECONDS + ${SMOKE_TIMEOUT:-120})) health
  while [ "$SECONDS" -lt "$until" ]; do
    [ "$(state '{{.State.Running}}')" = true ] || fail "the container ended, exit code $(state '{{.State.ExitCode}}')"
    health=$(state '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}')
    case $health in
      none) fail 'the image has no HEALTHCHECK' ;;
      unhealthy) fail 'the container is unhealthy' ;;
      healthy) [ -z "${SMOKE_LOG_PATTERN:-}" ] || docker logs "$SMOKE_CONTAINER" 2>&1 | grep -qF -- "$SMOKE_LOG_PATTERN" && return ;;
    esac
    sleep 1
  done
  fail "not healthy, or its log without \"${SMOKE_LOG_PATTERN:-}\", after ${SMOKE_TIMEOUT:-120} seconds"
}

# Every image carries its own licence and those of all it brings along. For
# Alpine's packages licenses/collect-licenses.sh writes APK-MANIFEST: name,
# version, licence, origin. The texts lie in a folder named after the origin.
# Debian's packages keep theirs in /usr/share/doc.
licences() (
  name=$(basename "${GITHUB_REPOSITORY:-$(git remote get-url origin)}" .git)
  work=$(mktemp -d)
  container=$(docker create "$image" none) # never started, but an image without a command needs one
  trap 'docker rm "$container" >/dev/null; rm -rf "$work"' EXIT
  t=$work/licences
  docker cp "$container:/usr/share/licenses" "$t" >/dev/null || fail 'the image has no /usr/share/licenses'
  [ -s "$t/$name/LICENSE" ] || fail "the image lacks /usr/share/licenses/$name/LICENSE"
  docker cp "$container:/usr/share/doc" "$work/debian" >/dev/null 2>&1 || mkdir -p "$work/debian"
  find "$work/debian" -type f ! -name copyright -delete
  [ -n "$(find "$t" "$work/debian" -mindepth 2 -type f -size +0 -not -path "$t/$name/*" -print -quit)" ] || fail 'the image has the licence text of nothing it brings along'
  [ ! -f go.mod ] || [ -s "$t/go/LICENSE" ] || fail 'the image lacks /usr/share/licenses/go/LICENSE'
  docker cp "$container:/lib/apk/db/installed" "$work/apk" >/dev/null 2>&1 \
    || ! docker cp "$container:/etc/alpine-release" "$work/" >/dev/null 2>&1 \
    || fail "the image lacks Alpine's list of packages, /lib/apk/db/installed"
  if [ -f "$work/apk" ]; then
    [ -f "$t/APK-MANIFEST" ] || fail 'the image lacks /usr/share/licenses/APK-MANIFEST'
    differ=$(LC_ALL=C comm -3 \
      <(awk '/^P:/ {p = substr($0, 3)} /^V:/ {v = substr($0, 3)} /^$/ && p {print p, v; p = ""} END {if (p) print p, v}' "$work/apk" | LC_ALL=C sort) \
      <(cut -d' ' -f1,2 "$t/APK-MANIFEST" | LC_ALL=C sort))
    [ -z "$differ" ] || fail "APK-MANIFEST and the installed packages differ (left: not listed, right: not installed):
$differ"
    # The repository keeps the names too, so that somebody hears of each package that comes or goes.
    [ -f licenses/APK-MANIFEST ] || fail 'the repository has no licenses/APK-MANIFEST, a list with the names of the packages in its image'
    differ=$(LC_ALL=C comm -3 <(awk 'NF {print $1}' licenses/APK-MANIFEST | LC_ALL=C sort -u) <(sed -n 's/^P://p' "$work/apk" | LC_ALL=C sort -u))
    [ -z "$differ" ] || fail "licenses/APK-MANIFEST and the packages of the image differ (left: gone from the image, right: new in it):
$differ"
    while read -r p; do
      [ -n "$(find "$t/$p" -type f -size +0 -print -quit 2>/dev/null)" ] || fail "the image lacks the licence text of Alpine's $p"
    done < <(sed -n 's/^o://p' "$work/apk" | sort -u)
  fi
  echo "$name: the licence texts are there"
)

# The version is written into an image when it is published (number.sh). A program that does
# not read it would say "dev" for ever.
version() {
  local said code
  [ -f go.mod ] || return 0
  if ! git grep -q BUILD_VERSION -- '*.go' ':(exclude)*_test.go'; then
    ! grep -qE '^ARG BUILD_VERSION' Dockerfile || fail 'the Dockerfile takes BUILD_VERSION while it builds, where it is always empty. Read the variable in the program when it starts'
    echo '::warning::No program here reads BUILD_VERSION, so this image will not know its version'
    return 0
  fi
  # A server that does not know the word would start, and can ignore that it is to stop.
  said=$(timeout -k 5 30 docker run --name version-$$ -e BUILD_VERSION=v0.0.1-tried "$image" version 2>&1) && code=0 || code=$?
  docker rm -f version-$$ >/dev/null 2>&1 || true
  [ "$code" = 0 ] || fail "started with the word \"version\", the image does not end well within 30 seconds, and says: ${said:-nothing}"
  case $said in
    *v0.0.1-tried*) echo 'it says its version' ;;
    *) fail "started with the word \"version\" and BUILD_VERSION=v0.0.1-tried, the image does not say it, but: ${said:-nothing}" ;;
  esac
}

clean() {
  local code=$?
  if [ "$code" -ne 0 ]; then
    docker logs "$SMOKE_CONTAINER" 2>&1 | tail -40 >&2 || true
    # What the health check itself said. An image without a shell often logs nothing of it.
    docker inspect --format '{{if .State.Health}}{{range .State.Health.Log}}health check, exit code {{.ExitCode}}: {{.Output}}{{println}}{{end}}{{end}}' "$SMOKE_CONTAINER" >&2 2>/dev/null || true
  fi
  docker rm -f "$SMOKE_CONTAINER" >/dev/null 2>&1 || true
  smoke_cleanup || true
}

smoke() {
  SMOKE_DIR=$PWD/tests
  # shellcheck disable=SC2329 # clean calls it, or the one of image-smoke.conf
  smoke_cleanup() { :; }
  smoke_verify() { :; }
  SMOKE_CONTAINER=smoke-$$
  # shellcheck disable=SC2034 # for smoke_verify, which may start the image a second time
  IMG=$image
  # shellcheck source=/dev/null
  . "$SMOKE_DIR/image-smoke.conf"
  # After the file, which may set a trap of its own for the time it is read.
  trap 'exit 143' TERM HUP
  trap clean EXIT
  # shellcheck disable=SC2086 # several words, none with a space in it
  docker run -d --name "$SMOKE_CONTAINER" ${SMOKE_RUN_ARGS:-} "$image" >/dev/null
  wait_healthy
  # In a shell of its own, so that a trap it sets does not take the place of clean.
  (smoke_verify)
  echo "${SMOKE_APP_NAME:-the image}: healthy, and smoke_verify is content"
}

# Each of them runs, whatever the others say. In a shell of its own, and in no
# condition: there a failing line would not end it.
failed=
try() { # <what it is> <command>...
  local code
  set +e
  (
    set -e
    "${@:2}"
  )
  code=$?
  set -e
  [ "$code" -eq 0 ] || failed="$failed, $1"
}
try 'the licence texts' licences
try 'the version' version
if [ -f tests/image-smoke.conf ]; then try tests/image-smoke.conf smoke; fi
if [ -f tests/image-test.sh ]; then try tests/image-test.sh bash tests/image-test.sh "$image"; fi
[ -f tests/image-smoke.conf ] || [ -f tests/image-test.sh ] || fail 'the repository has neither tests/image-smoke.conf nor tests/image-test.sh'
[ -z "$failed" ] || fail "this did not pass: ${failed#, }"
