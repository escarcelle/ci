#!/usr/bin/env bash
# images.sh build | plan: the images of a repository beside the one at its top. Each is a folder
# images/<name> with a Dockerfile, and a target of the same name in docker-bake.hcl, which also
# says what builds on what (contexts, "target:<other>"). Its package is <repository>-<name>.
#   build  builds all of them at once, loads them as <repository>-<name>:test, and says so in "built"
#   plan   the jobs that publish them, as outputs of a step: names, and the lists first, second
#          and third. What builds on another image waits for the one of the same commit, so that
#          a machine loads what they share only once.
set -euo pipefail
repository=${GITHUB_REPOSITORY#*/} image=ghcr.io/$GITHUB_REPOSITORY

[ -f docker-bake.hcl ] || {
  printf 'names=[]\nfirst=[]\nsecond=[]\nthird=[]\n'
  exit 0
}
# Named, because bake reads a compose.yaml beside it too.
bake() { docker buildx bake --file docker-bake.hcl "$@"; }
all=$(bake --print 2>/dev/null) || {
  bake --print
  exit 1
}
differ=$(LC_ALL=C comm -3 <(find images -mindepth 2 -maxdepth 2 -name Dockerfile -printf '%h\n' | cut -d/ -f2 | LC_ALL=C sort) <(jq -r '.target | keys[]' <<<"$all" | LC_ALL=C sort))
[ -z "$differ" ] || {
  echo "::error file=docker-bake.hcl::The folders in images/ and the targets of the default group differ (left: no target, right: no folder): $(paste -sd' ' <<<"$differ")"
  exit 1
}

case $1 in
  build)
    mapfile -t tags < <(jq -r --arg r "$repository" '.target | keys[] | "--set=\(.).tags=\($r)-\(.):test"' <<<"$all")
    bake --load "${tags[@]}" >&2
    jq -r --arg r "$repository" '"built=\([.target | keys[] | "\($r)-\(.):test"] | join(" "))"' <<<"$all"
    ;;
  plan)
    jq -r --arg image "$image" --arg tag "sha-$GITHUB_SHA" --arg run "$GITHUB_RUN_ID" '
      .target as $all
      | def parents($t): [$all[$t].contexts // {} | to_entries[] | select(.value | startswith("target:")) | {name: .key, target: .value[7:]}];
        def depth($t): [parents($t)[] | depth(.target) + 1] | max // 0;
        [$all | keys[] | {name: ., depth: depth(.), set: ([
          "*.platform=linux/amd64", "*.platform=linux/arm64",
          "*.args.PKG_REFRESH=\($run)",
          (. as $t | parents($t)[] | "\($t).contexts.\(.name)=docker-image://\($image)-\(.target):\($tag)")] | join("\n"))}]
      | if any(.[]; .depth > 2) then error("more than three images build on each other") else . end
      | . as $rows
      | "names=\(map(.name) | tojson)",
        (["first", "second", "third"] | to_entries[] | . as $step | "\(.value)=\([$rows[] | select(.depth == $step.key) | {name, set}] | tojson)")' <<<"$all"
    ;;
  *) exit 2 ;;
esac
