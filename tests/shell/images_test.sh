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
  'run --rm --entrypoint true '*) [ "$5" != "${DEAD:-}" ] ;;
  'buildx imagetools inspect '*)
    [ ! -s "$ROOT/twice" ] || { rm "$ROOT/twice" && printf 'not found\nnot found\n' >&2 && exit 1; }
    [ ! -s "$ROOT/fails" ] || { sed -i 1d "$ROOT/fails" && echo '503 Service Unavailable' >&2 && exit 1; }
    [ ! -s "$ROOT/lacks" ] || { sed -i 1d "$ROOT/lacks" && echo "$4: not found" >&2 && exit 1; }
    f=$ROOT/${4##*/}; if [ -f "$f" ]; then cat "$f"; else echo "${WHY:-$4: not found}" >&2; exit 1; fi ;;
  *) exit 9 ;;
esac
STUB
cat >"$root/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "asked $3"
exit "${PROOF:-0}"
STUB
printf '#!/bin/sh\necho amd64\n' >"$root/bin/dpkg"
printf '#!/bin/sh\n' >"$root/bin/sleep"
chmod +x "$root/bin/"*
export PATH=$root/bin:$PATH ROOT=$root GITHUB_REPOSITORY=o/r GITHUB_SHA=c1 GITHUB_RUN_ID=7
work=$root/work && mkdir "$work" && cd "$work" || exit 1

images() { bash "$configs/images.sh" "$@" 2>/dev/null; }
is 'one image needs nothing' "$(images plan | paste -sd' ')" 'names=[] first=[] second=[] third=[]'
for name in base build browser host; do mkdir -p "images/$name" && touch "images/$name/Dockerfile"; done
said() { images "$1" | grep -oE 'need a docker-bake|need tests/images-test|differ|both kinds|No context|More than three'; }
is 'images without the file are refused' "$(said plan)" 'need a docker-bake'
touch docker-bake.hcl
is 'and images that nothing starts' "$(said build)" 'need tests/images-test'
mkdir tests && touch tests/images-test.sh
cat >"$root/bake.json" <<'JSON'
{"group": {"default": {"targets": ["base", "build", "browser", "host"]}}, "target": {
  "base": {"context": ".", "platforms": ["linux/amd64", "linux/arm64"], "dockerfile": "images/base/Dockerfile"},
  "build": {"platforms": ["linux/amd64", "linux/arm64"], "dockerfile": "images/build/Dockerfile", "contexts": {"ghcr.io/o/r-base:dev": "target:base"}},
  "browser": {"platforms": ["linux/amd64", "linux/arm64"], "dockerfile": "images/browser/Dockerfile", "contexts": {"ghcr.io/o/r-build:dev": "target:build", "files": "./files"}},
  "host": {"platforms": ["linux/amd64", "linux/arm64"], "dockerfile": "images/host/Dockerfile"}}}
JSON
is 'each waits for the one it builds on' "$(images plan | sed -n 's/^\([a-z]*\)=\(.*\)/\1 \2/p' | while read -r step list; do echo "$step $(jq -r 'map(.name? // .) | join(",")' <<<"$list")"; done | paste -sd' ')" \
  'names base,browser,build,host first base,host second build third browser'
is 'and takes it from the same run' "$(images plan | sed -n 's/^third=//p' | jq -r '.[0].set')" \
  $'*.args.PKG_REFRESH=7\nbrowser.contexts.ghcr.io/o/r-build:dev=docker-image://ghcr.io/o/r-build:run-7'
is 'all are built at once under one kind of name' "$(images build) $(cat "$root/built")" \
  'built=r-base:test r-browser:test r-build:test r-host:test --set=*.platform=linux/amd64 --set=base.tags=r-base:test --set=browser.tags=r-browser:test --set=build.tags=r-build:test --set=host.tags=r-host:test'
cp "$root/bake.json" "$root/good"
jq 'del(.target.host.platforms[1])' "$root/good" >"$root/bake.json"
is 'one for a single kind of machine is refused' "$(said plan)" 'both kinds'
cp "$root/good" "$root/bake.json"
mkdir -p images/late && touch images/late/Dockerfile
is 'a folder that is no target is refused' "$(said plan)" differ
rm -r images/late && cp "$root/bake.json" "$root/good"
jq '.target.host.dockerfile = "images/base/Dockerfile"' "$root/good" >"$root/bake.json"
is 'and a target that builds another folder' "$(said build)" differ
cp "$root/good" "$root/bake.json"
is 'and a name that is none of its contexts' "$(echo 'FROM --platform=x ghcr.io/o/r-base:dev@sha256:old AS a' >images/build/Dockerfile && said build)" 'No context'
echo 'FROM ghcr.io/o/r-base:dev' >images/build/Dockerfile
is 'but not the right one' "$(images plan | grep -c names)" 1
is 'nor one below another image' "$(printf 'from ghcr.io/o/r-base:dev AS a\nCOPY --from=ghcr.io/o/r-host:dev /a /a\n' >images/build/Dockerfile && said build)" 'No context'
printf '# as in ghcr.io/o/r-host:dev\nFROM ghcr.io/o/r-base:dev\n' >images/build/Dockerfile
echo 'FROM ghcr.io/o/r-base:dev' >Dockerfile
is 'nor for the image at the top' "$(said build)" 'No context'
echo 'FROM ghcr.io/o/r' >Dockerfile
is 'also without a version, which is the newest stable one' "$(said build)" 'No context'
printf 'FROM alpine\nRUN --mount=type=bind,from=ghcr.io/o/r-base:dev,source=/a true\n' >images/build/Dockerfile
echo 'FROM ghcr.io/o/reader:dev' >Dockerfile
is 'another repository is none of this' "$(images plan | grep -c names)" 1
is 'and an image that does not start' "$(DEAD=r-host:test images build | grep -o 'image host does not')" 'image host does not'
jq '.target.host.contexts = {"x": "target:browser"}' "$root/good" >"$root/bake.json"
is 'four on top of each other are refused at once' "$(said build)" 'More than three'

# shellcheck disable=SC2016 # for the stand-in
cp "$configs/choose.sh" "$root/" && printf 'echo "numbered $2 as $3"\n' >"$root/number.sh"
cp "$configs/again.sh" "$root/"
choose() { TAGS=${TAGS:-[]} VERSION=${VERSION:-v1.0.0} FROM=${FROM:-} bash "$root/choose.sh" ghcr.io/o/r "$@" 2>/dev/null; }
is 'a new version gets what was just built' "$(choose sha256:new)" 'numbered sha256:new as v1.0.0'
echo sha256:test >"$root/r:v1.0.0-dev.3"
is 'a stable one gets the image of its test version' "$(FROM=v1.0.0-dev.3 choose)" 'numbered sha256:test as v1.0.0'
is 'but only when it was built here' "$(FROM=v1.0.0-dev.3 PROOF=1 choose)" ''
echo sha256:old >"$root/r:v1.0.0"
is 'a version keeps the image it has' "$(choose sha256:new)" sha256:old
is 'but is not asked for one whose tag is still to be made' "$(TAGS='["sub/v1.0.0", "v1.0.0"]' choose sha256:new)" 'numbered sha256:new as v1.0.0'
is 'the tag of another part says nothing' "$(TAGS='["sub/v1.0.0"]' choose sha256:new)" sha256:old
printf '1\n2\n' >"$root/lacks"
is 'also when a server of the registry does not have it yet' "$(choose sha256:new)" sha256:old
is 'but not one that somebody else has put there' "$(PROOF=1 choose sha256:new)" ''
rm "$root/r:v1.0.0"
is 'and a registry that does not answer stops it' "$(WHY='503 Service Unavailable' choose sha256:new)" ''
printf '503\n503\n' >"$root/fails"
is 'also when only its last answer is "not found"' "$(choose sha256:new)" ''
echo 1 >"$root/twice" && echo 1 >"$root/fails"
is 'and an answer that says it twice counts once' "$(choose sha256:new)" ''
is 'and so does no image at all' "$(choose)" ''

[ "$failures" = 0 ] || { echo "$failures failed" && exit 1; }
