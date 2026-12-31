#!/usr/bin/env bash
# look.sh <organisation>: looks at each public repository from outside and prints a line for
# whatever needs a hand. It sees what everybody sees. What only an owner sees, such as how
# requests are merged, apply.sh sets again.
set -euo pipefail
owner=$1 here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "$(mktemp -d)"

say() { echo "- [$repository](https://github.com/$owner/$repository): $*"; }
get() { gh api "repos/$owner/$repository${1:+/$1}" "${@:2}"; }
there() { # <path>: is there such a thing? Another answer than yes or no ends the run
  get "$1" --silent 2>why || { grep -q 'HTTP 404' why || { cat why >&2 && exit 1; } && return 1; }
}
hours() { echo $((($(date +%s) - $(date -d "$1" +%s)) / 3600)); }

rules() {
  local id file
  get 'rulesets?includes_parents=false' --jq '.[].id' >ids
  while read -r id; do get "rulesets/$id"; done <ids | jq -s . >have
  for file in "$here"/*.json; do
    jq -e --slurpfile want "$file" '($want[0] | del(.bypass_actors)) as $want
      | any(.[]; .name == $want.name and contains($want) and (.rules | length) == ($want.rules | length))' have >same \
      || jq -e . same >/dev/null || say "the rule \"$(jq -r .name "$file")\" is missing or was changed. \`settings/apply.sh $repository\` sets it again"
  done
  jq -r '.[].name' have | grep -vxFf <(jq -r .name "$here"/*.json) | while read -r name; do say "it has a rule that is not ours, \"$name\". \`settings/apply.sh $repository\` takes it away"; done || true
}

nights() {
  local night
  get 'actions/workflows?per_page=100' --paginate --jq '.workflows[]' >workflows
  jq -r 'select(.state == "disabled_inactivity") | .html_url' workflows | while read -r url; do
    say "GitHub switched timed runs off. The button on that page switches them on again: $url"
  done
  if ! there contents/.github/workflows/ci.yaml; then
    say 'nothing is checked in it, because it has no .github/workflows/ci.yaml'
  else
    # A run that GitHub refused to start is in the list too.
    night=$(get 'actions/workflows/ci.yaml/runs?event=schedule&per_page=20' --jq '[.workflow_runs[] | select(.conclusion != "startup_failure")][0].created_at // empty')
    [ -n "$night" ] || night=$(get 'commits?path=.github/workflows/ci.yaml&per_page=1' --jq '.[0].commit.committer.date')
    [ "$(hours "$night")" -lt 60 ] || say "its nights have not run for 60 hours, see https://github.com/$owner/$repository/actions/workflows/ci.yaml"
  fi
  jq -e -s 'any(.[]; .path == "dynamic/github-code-scanning/codeql" and .state == "active")' workflows >/dev/null \
    || say "GitHub's search for faults in code (CodeQL) is off. \`settings/apply.sh $repository\` switches it on"
}

image() {
  local token code
  [ "$(get git/matching-refs/tags/v --jq length)" != 0 ] || return 0
  token=$(curl -sS --retry 5 "https://ghcr.io/token?scope=repository:$owner/$repository:pull" | jq -r '.token // ""')
  code=$(curl -sS --retry 5 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $token" -H 'Accept: application/vnd.oci.image.index.v1+json' "https://ghcr.io/v2/$owner/$repository/manifests/dev")
  [ "$code" = 200 ] || say "nobody can fetch \`ghcr.io/$owner/$repository:dev\` without a sign-in ($code). Either there is none yet, or it is private, as each new one is until somebody makes it public: https://github.com/orgs/$owner/packages/container/$repository/settings"
}

versions() {
  local tag
  get 'tags?per_page=100' --jq '.[].name' | { grep -E '(^|/)v[0-9]+\.[0-9]+\.[0-9]+$' || true; } | { grep -v '^legacy/' || true; } | head -10 | while read -r tag; do
    there "releases/tags/$tag" || say "the stable version \`$tag\` has no page"
  done
}

# GitHub counts who uses one package of a repository, and chooses which. No API tells it.
used() {
  local want shown
  want=$(get contents/go.mod -H 'Accept: application/vnd.github.raw' 2>/dev/null | awk '$1 == "module" { print $2 }') \
    || want=$(get contents/package.json -H 'Accept: application/vnd.github.raw' 2>/dev/null | jq -r '.name // ""') || return 0
  curl -sSL --retry 5 "https://github.com/$owner/$repository/network/dependents" >page
  shown=$(grep -oE 'content="Network Dependents · [^"]+ repositories"' page | sed -E 's/.* · (.+) repositories"/\1/' | head -1)
  if [ -n "$want" ] && [ -n "$shown" ] && [ "$shown" != "$want" ] && grep -qF "$want" page; then
    say "\"Used by\" counts \`$shown\` and not \`$want\`. Only a person can choose it, at the bottom of https://github.com/$owner/$repository/settings"
  fi
}

gh api --paginate "orgs/$owner/repos?type=public&per_page=100" --jq '.[] | select(.archived | not) | .name' >repositories
[ -s repositories ]
while read -r repository <&3; do
  get '' >about
  # A place where the tests of a program make and break things on purpose.
  if jq -e '.topics | index("sandbox")' about >/dev/null; then continue; fi
  [ "$(jq -r .default_branch about)" = dev ] || say "people see the branch \`$(jq -r .default_branch about)\` first, and not \`dev\`"
  [ "$(get private-vulnerability-reporting --jq .enabled)" = true ] || say "nobody can report a hole in private. \`settings/apply.sh $repository\` switches it on"
  rules
  nights
  versions
  app=
  if there contents/Dockerfile; then
    app=1
    image
  fi
  case $(jq -r '.description // ""' about) in
    Throwaway*) continue ;; # nobody is to find it
    '') say 'it has no description' ;;
  esac
  topics=$(jq '.topics | length' about)
  # Nobody looks for a repository whose name begins with a point.
  if [ "${repository#.}" = "$repository" ] && { [ "$topics" -lt 5 ] || [ "$topics" -gt 10 ]; }; then say "it has $topics topics, and 5 to 10 help people find it"; fi
  [ "$(jq -r '.license.spdx_id // "NOASSERTION"' about)" != NOASSERTION ] || say 'GitHub finds no licence in it'
  there contents/README.md || say 'it has no README.md'
  [ -n "$app" ] || used
done 3<repositories
echo "looked at $(wc -l <repositories) repositories" >&2
