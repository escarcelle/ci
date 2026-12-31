#!/usr/bin/env bash
# Tests configs/images.sh and configs/choose.sh with a docker and a gh that answer from files.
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
  'buildx bake --file docker-bake.hcl --print') cat "$ROOT/bake.json" ;;
  'buildx bake --file docker-bake.hcl --load '*) echo "${*:6}" >"$ROOT/built" ;;
  'buildx imagetools inspect '*) f=$ROOT/${4##*/}; if [ -f "$f" ]; then cat "$f"; else echo "${WHY:-$4: not found}" >&2; exit 1; fi ;;
  *) exit 9 ;;
esac
STUB
cat >"$root/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "asked $3"
exit "${PROOF:-0}"
STUB
chmod +x "$root/bin/docker" "$root/bin/gh"
export PATH=$root/bin:$PATH ROOT=$root GITHUB_REPOSITORY=o/r GITHUB_SHA=c1 GITHUB_RUN_ID=7
work=$root/work && mkdir "$work" && cd "$work" || exit 1

is 'one image needs nothing' "$(bash "$configs/images.sh" plan | paste -sd' ')" 'names=[] first=[] second=[] third=[]'
touch docker-bake.hcl
for name in base build browser host; do mkdir -p "images/$name" && touch "images/$name/Dockerfile"; done
cat >"$root/bake.json" <<'JSON'
{"group": {"default": {"targets": ["base", "build", "browser", "host"]}}, "target": {
  "base": {"context": ".", "dockerfile": "images/base/Dockerfile"},
  "build": {"contexts": {"ghcr.io/o/r-base:dev": "target:base"}},
  "browser": {"contexts": {"ghcr.io/o/r-build:dev": "target:build", "files": "./files"}},
  "host": {}}}
JSON
is 'each waits for the one it builds on' "$(bash "$configs/images.sh" plan | sed -n 's/^\([a-z]*\)=\(.*\)/\1 \2/p' | while read -r step list; do echo "$step $(jq -r 'map(.name? // .) | join(",")' <<<"$list")"; done | paste -sd' ')" \
  'names base,browser,build,host first base,host second build third browser'
is 'and takes it from the same commit' "$(bash "$configs/images.sh" plan | sed -n 's/^third=//p' | jq -r '.[0].set')" \
  $'*.platform=linux/amd64\n*.platform=linux/arm64\n*.args.PKG_REFRESH=7\nbrowser.contexts.ghcr.io/o/r-build:dev=docker-image://ghcr.io/o/r-build:sha-c1'
is 'all are built at once under one kind of name' "$(bash "$configs/images.sh" build) $(cat "$root/built")" \
  'built=r-base:test r-browser:test r-build:test r-host:test --set=base.tags=r-base:test --set=browser.tags=r-browser:test --set=build.tags=r-build:test --set=host.tags=r-host:test'
mkdir -p images/late && touch images/late/Dockerfile
is 'a folder that is no target is refused' "$(bash "$configs/images.sh" plan >/dev/null && echo taken)" ''
rm -r images/late
jq '.target.host.contexts = {"x": "target:browser"}' "$root/bake.json" >"$root/deep" && mv "$root/deep" "$root/bake.json"
is 'four on top of each other are refused' "$(bash "$configs/images.sh" plan 2>/dev/null)" ''

# shellcheck disable=SC2016 # for the stand-in
cp "$configs/choose.sh" "$root/" && printf 'echo "numbered $2 as $3"\n' >"$root/number.sh"
choose() { VERSION=${VERSION:-v1.0.0} FROM=${FROM:-} bash "$root/choose.sh" ghcr.io/o/r "$@" 2>/dev/null; }
is 'a new version gets what was just built' "$(choose sha256:new)" 'numbered sha256:new as v1.0.0'
echo sha256:test >"$root/r:v1.0.0-dev.3"
is 'a stable one gets the image of its test version' "$(FROM=v1.0.0-dev.3 choose)" 'numbered sha256:test as v1.0.0'
is 'but only when it was built here' "$(FROM=v1.0.0-dev.3 PROOF=1 choose)" ''
echo sha256:old >"$root/r:v1.0.0"
is 'a version keeps the image it has' "$(choose sha256:new)" sha256:old
is 'but not one that somebody else has put there' "$(PROOF=1 choose sha256:new)" ''
rm "$root/r:v1.0.0"
is 'and a registry that does not answer stops it' "$(WHY='503 Service Unavailable' choose sha256:new)" ''
is 'and so does no image at all' "$(choose)" ''

[ "$failures" = 0 ] || { echo "$failures failed" && exit 1; }
