#!/usr/bin/env bash
# images.sh build | plan: the images of a repository beside the one at its top. Each is a folder
# images/<name> with a Dockerfile, and a target of the same name in docker-bake.hcl, which also
# says what builds on what (contexts, "target:<other>"). Its package is <repository>-<name>.
#   build  builds all of them at once, loads them as <repository>-<name>:test, starts each with
#          the program `true`, as the publication will, and says so in "built"
#   plan   the jobs that publish them, as outputs of a step: names, and the lists first, second
#          and third. What builds on another image waits for the one of the same run, so that
#          a machine loads what they share only once.
set -euo pipefail
repository=${GITHUB_REPOSITORY#*/} image=ghcr.io/$GITHUB_REPOSITORY

folders=
[ ! -d images ] || folders=$(find images -mindepth 2 -maxdepth 2 -name Dockerfile -printf '%h\n' | cut -d/ -f2 | LC_ALL=C sort)
if [ -z "$folders" ] && [ ! -f docker-bake.hcl ]; then
  printf 'names=[]\nfirst=[]\nsecond=[]\nthird=[]\n'
  exit 0
fi
refuse() {
  echo "::error file=docker-bake.hcl::$*"
  exit 1
}
[ -f docker-bake.hcl ] || refuse "The images in images/ need a docker-bake.hcl at the top: $(paste -sd' ' <<<"$folders")"
[ -f tests/images-test.sh ] || refuse 'The images in images/ need tests/images-test.sh, which starts them'
# Named, because bake reads a compose.yaml beside it too.
bake() { docker buildx bake --file docker-bake.hcl "$@"; }
all=$(bake --print 2>/dev/null) || {
  bake --print
  exit 1
}
differ=$(LC_ALL=C comm -3 <(awk '{ print $1, "images/" $1 "/Dockerfile" }' <<<"$folders") <(jq -r '.target | to_entries[] | "\(.key) \(.value.dockerfile)"' <<<"$all" | LC_ALL=C sort))
[ -z "$differ" ] || refuse "The folders in images/ and the targets of the default group differ (left: the folder, right: the target): $(paste -sd' ' <<<"$differ")"
one=$(jq -r '[.target | to_entries[] | select((.value.platforms // [] | sort) != ["linux/amd64", "linux/arm64"]).key] | join(" ")' <<<"$all")
[ -z "$one" ] || refuse "These targets are not made for both kinds of machine, platforms = [\"linux/amd64\", \"linux/arm64\"]: $one"
# An image of this repository that is not letter for letter one of the contexts would come in as it
# was published last, without a word. The Dockerfile at the top has no contexts.
own() {
  sed '/^[[:space:]]*#/d' "$1" | grep -oE "${image//./\\.}([-:@][^[:space:]\"',]*)?(\$|[[:space:]\"',])" | sed "s/[[:space:]\"',]\$//"
}
loose=$({
  while read -r name; do
    own "images/$name/Dockerfile" \
      | grep -vxFf <(jq -r --arg t "$name" '.target[$t].contexts // {} | to_entries[] | select(.value | startswith("target:")).key' <<<"$all") \
      | sed "s|^|images/$name takes |"
  done <<<"$folders"
  [ ! -f Dockerfile ] || own Dockerfile | sed 's|^|the Dockerfile at the top takes |'
}) || true
[ -z "$loose" ] || refuse "No context of its target has exactly this name: $(paste -sd, <<<"$loose")"
rows=$(jq -ce --arg image "$image" --arg run "$GITHUB_RUN_ID" '
  .target as $all
  | def parents($t): [$all[$t].contexts // {} | to_entries[] | select(.value | startswith("target:")) | {name: .key, target: .value[7:]}];
    def depth($t): [parents($t)[] | depth(.target) + 1] | max // 0;
    [$all | keys[] | {name: ., depth: depth(.), set: ([
      "*.args.PKG_REFRESH=\($run)",
      (. as $t | parents($t)[] | "\($t).contexts.\(.name)=docker-image://\($image)-\(.target):run-\($run)")] | join("\n"))}]' <<<"$all")
jq -e 'all(.[]; .depth < 3)' <<<"$rows" >/dev/null || refuse 'More than three images build on each other, and the publication has three steps'

case $1 in
  build)
    mapfile -t tags < <(jq -r --arg r "$repository" '.[] | "--set=\(.name).tags=\($r)-\(.name):test"' <<<"$rows")
    bake --load --set="*.platform=linux/$(dpkg --print-architecture)" "${tags[@]}" >&2
    for name in $folders; do
      docker run --rm --entrypoint true "$repository-$name:test" >&2 || refuse "The image $name does not start with the program \`true\`"
    done
    jq -r --arg r "$repository" '"built=\(map("\($r)-\(.name):test") | join(" "))"' <<<"$rows"
    ;;
  plan)
    jq -r '. as $rows | "names=\(map(.name) | tojson)",
      (["first", "second", "third"] | to_entries[] | . as $step | "\(.value)=\([$rows[] | select(.depth == $step.key) | {name, set}] | tojson)")' <<<"$rows"
    ;;
  *) exit 2 ;;
esac
