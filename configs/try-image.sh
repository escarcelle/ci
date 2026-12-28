#!/usr/bin/env bash
# try-image.sh <image>, started in the root of a repository: runs the tests the
# repository has for its image.
#   tests/image-smoke.conf  starts the image, waits until it is healthy, looks at
#                           its licence texts and then calls smoke_verify
#   tests/image-test.sh     gets the image as its argument and does all by itself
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

# Every image carries its own licence and those of all it brings along. Alpine's
# packages stand in APK-MANIFEST, name first.
licences() {
  local t=$tmp/licences missing
  docker cp "$SMOKE_CONTAINER:/usr/share/licenses" "$t" >/dev/null || fail 'the image has no /usr/share/licenses'
  [ -f "$t/$SMOKE_APP_NAME/LICENSE" ] || fail "the image lacks /usr/share/licenses/$SMOKE_APP_NAME/LICENSE"
  [ "$(find "$t" -mindepth 1 -maxdepth 1 -type d | wc -l)" -gt 1 ] || fail 'the image names the licence of nothing it brings along'
  if docker cp "$SMOKE_CONTAINER:/lib/apk/db/installed" "$tmp/apk" >/dev/null 2>&1; then
    [ -f "$t/APK-MANIFEST" ] || fail 'the image lacks /usr/share/licenses/APK-MANIFEST'
    missing=$(LC_ALL=C comm -3 <(sed -n 's/^P://p' "$tmp/apk" | LC_ALL=C sort -u) <(awk 'NF {print $1}' "$t/APK-MANIFEST" | LC_ALL=C sort -u))
    [ -z "$missing" ] || fail "APK-MANIFEST and the installed packages differ (not listed, or listed and not installed):
$missing"
  fi
}

clean() {
  local code=$?
  [ "$code" -eq 0 ] || docker logs "$SMOKE_CONTAINER" 2>&1 | tail -40 >&2 || true
  docker rm -f "$SMOKE_CONTAINER" >/dev/null 2>&1 || true
  smoke_cleanup || true
  rm -rf "$tmp"
}

smoke() {
  SMOKE_DIR=$PWD/tests
  # shellcheck disable=SC2329 # clean calls it, or the one of image-smoke.conf
  smoke_cleanup() { :; }
  smoke_verify() { :; }
  tmp=$(mktemp -d)
  trap 'exit 143' TERM HUP
  trap clean EXIT
  SMOKE_CONTAINER=smoke-$$
  # shellcheck source=/dev/null
  . "$SMOKE_DIR/image-smoke.conf"
  # shellcheck disable=SC2086 # several words, none with a space in it
  docker run -d --name "$SMOKE_CONTAINER" ${SMOKE_RUN_ARGS:-} "$image" >/dev/null
  wait_healthy
  licences
  smoke_verify
  echo "$SMOKE_APP_NAME: healthy, its licences are there, smoke_verify is content"
}

tests=0
if [ -f tests/image-smoke.conf ]; then
  # In a shell of its own, and in no condition: there a failing line would not end it.
  (smoke)
  tests=1
fi
if [ -f tests/image-test.sh ]; then
  bash tests/image-test.sh "$image"
  tests=1
fi
[ "$tests" = 1 ] || fail 'the repository has neither tests/image-smoke.conf nor tests/image-test.sh'
