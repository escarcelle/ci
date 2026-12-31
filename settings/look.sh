#!/usr/bin/env bash
# look.sh <organisation> [<repository>]: looks at each public repository from outside, or at one,
# and prints a line for whatever needs a hand. It sees what everybody sees. What only an owner
# sees, apply.sh sets again: how requests are merged, who may go around a rule, whether Actions
# and the search for keys are on. It ends with an error when it could not look at all of them,
# after the lines of the others.
set -euo pipefail
owner=$1 repository=${2:-} here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "$(mktemp -d)"

say() { echo "- [$repository](https://github.com/$owner/$repository): $*"; }
get() { gh api "repos/$owner/$repository${1:+/$1}" "${@:2}"; }
has() { grep -qxF -- "$1" files; }
hours() { echo $((($(date +%s) - $(date -d "$1" +%s)) / 3600)); }

rules() {
  local id file
  get 'rulesets?includes_parents=false' --jq '.[].id' >ids
  : >have
  while read -r id; do get "rulesets/$id" >>have; done <ids
  for file in "$here"/*.json; do
    # GitHub adds settings of its own. Those of the file have to be there as they are.
    jq -s --slurpfile want "$file" '
      def fits($w):
        if $w | type == "object" then . as $h | all($w | keys[]; . as $k | $h[$k] | fits($w[$k]))
        elif $w | type == "array" then . as $h | type == "array" and length == ($w | length) and all($w[]; . as $x | any($h[]; fits($x)))
        else . == $w end;
      ($want[0] | del(.bypass_actors)) as $want | any(.[]; fits($want))' have >same
    [ "$(cat same)" = true ] || say "the rule \"$(jq -r .name "$file")\" is missing or was changed. \`settings/apply.sh $repository\` sets it again"
  done
  jq -r .name "$here"/*.json >ours
  jq -r .name have >theirs
  while read -r id; do
    grep -qxF -- "$id" ours || say "it has a rule that is not ours, \"$id\". \`settings/apply.sh $repository\` takes it away"
  done <theirs
}

nights() {
  local night url
  get 'actions/workflows?per_page=100' --paginate --jq '.workflows[]' >workflows
  jq -r 'select(.state == "disabled_inactivity") | .html_url' workflows >off
  while read -r url; do say "GitHub switched timed runs off. The button on that page switches them on again: $url"; done <off
  get git/trees/HEAD:.github/workflows --jq '.tree[].path' >flows 2>why || grep -q 'HTTP 404' why
  if ! grep -qx ci.yaml flows; then
    say 'nothing is checked in it, because it has no .github/workflows/ci.yaml'
  else
    get contents/.github/workflows/ci.yaml -H 'Accept: application/vnd.github.raw' >ci
    if ! grep -qE 'uses: (escarcelle/ci|\$)/\.github/workflows/validate\.yaml' ci || ! grep -qE '^  pull_request:' ci || ! grep -qE '^  merge_group:' ci || grep -qE '^ +paths' ci; then
      say 'its .github/workflows/ci.yaml does not check every request, and again in the merge queue. Copy the one of trial-app'
    fi
    # A run that GitHub refused to start is in the list too.
    night=$(get 'actions/workflows/ci.yaml/runs?event=schedule&per_page=20' --jq '[.workflow_runs[] | select(.conclusion != "startup_failure")][0].created_at // empty')
    [ -n "$night" ] || night=$(get 'commits?path=.github/workflows/ci.yaml&per_page=1' --jq '.[0].commit.committer.date')
    [ "$(hours "$night")" -lt 60 ] || say "its nights have not run for 60 hours, see https://github.com/$owner/$repository/actions/workflows/ci.yaml"
  fi
  [ -n "$(jq -r 'select(.path == "dynamic/github-code-scanning/codeql" and .state == "active") | 1' workflows)" ] \
    || say "GitHub's search for faults in code (CodeQL) is off. \`settings/apply.sh $repository\` switches it on"
}

versions() {
  local tag
  git ls-remote --tags --refs "https://github.com/$owner/$repository" >tags
  sed -nE 's#^[0-9a-f]+\trefs/tags/((.*/)?v[0-9]+\.[0-9]+\.[0-9]+)$#\1#p' tags | sed '/^legacy\//d' >stable
  [ -s stable ] || return 0
  get 'releases?per_page=100' --paginate --jq '.[].tag_name' >pages
  while read -r tag; do
    grep -qxF -- "$tag" pages || say "the stable version \`$tag\` has no page"
  done <stable
}

image() {
  local token code
  grep -q $'\trefs/tags/v' tags || return 0
  token=$(curl -sS --retry 5 "https://ghcr.io/token?scope=repository:$owner/$repository:pull" | jq -r '.token // ""')
  code=$(curl -sS --retry 5 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $token" \
    -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json' "https://ghcr.io/v2/$owner/$repository/manifests/dev")
  case $code in
    200) ;;
    401 | 403 | 404) say "nobody can fetch \`ghcr.io/$owner/$repository:dev\` without a sign-in ($code). Either there is none yet, or it is private, as each new one is until somebody makes it public: https://github.com/orgs/$owner/packages/container/$repository/settings" ;;
    *) echo "ghcr.io answers $code" >&2 && return 1 ;;
  esac
}

# GitHub counts who uses one package of a repository, and chooses which. No API tells it.
used() {
  local want shown
  if has go.mod; then
    want=$(get contents/go.mod -H 'Accept: application/vnd.github.raw' | awk '$1 == "module" { print $2 }')
  elif has package.json; then
    want=$(get contents/package.json -H 'Accept: application/vnd.github.raw' | jq -r '.name // ""')
  else
    return 0
  fi
  curl -fsSL --retry 5 "https://github.com/$owner/$repository/network/dependents" >page
  shown=$(sed -nE 's/.*content="Network Dependents · [^"]* · ([^"]+) repositories".*/\1/p' page | head -1)
  if [ -n "$want" ] && [ -n "$shown" ] && [ "$shown" != "$want" ] && grep -qF -- "$want" page; then
    say "\"Used by\" counts \`$shown\` and not \`$want\`. Only a person can choose it, at the bottom of https://github.com/$owner/$repository/settings"
  fi
}

look() {
  local topics
  repository=$1
  get '' >about
  # A place where the tests of a program make and break things on purpose.
  [ "$(jq '.topics | index("sandbox")' about)" = null ] || return 0
  [ "$(jq -r .default_branch about)" = dev ] || say "people see the branch \`$(jq -r .default_branch about)\` first, and not \`dev\`"
  get private-vulnerability-reporting >reports
  [ "$(jq .enabled reports)" = true ] || say "nobody can report a hole in private. \`settings/apply.sh $repository\` switches it on"
  get "branches/$(jq -r .default_branch about)" >branch
  [ "$(jq .protection.enabled branch)" != true ] || say "beside our rules it has an old branch protection. \`settings/apply.sh $repository\` takes it away"
  rules
  nights
  versions
  get git/trees/HEAD --jq '.tree[].path' >files
  ! has Dockerfile || image
  [ "$(jq -r '.license.spdx_id // "NOASSERTION"' about)" != NOASSERTION ] || say 'GitHub finds no licence in it'
  has README.md || say 'it has no README.md'
  case $(jq -r '.description // ""' about) in
    Throwaway*) return ;; # nobody is to find it
    '') say 'it has no description' ;;
  esac
  topics=$(jq '.topics | length' about)
  # Nobody looks for a repository whose name begins with a point.
  if [ "${repository#.}" = "$repository" ] && { [ "$topics" -lt 5 ] || [ "$topics" -gt 10 ]; }; then
    say "it has $topics topics, and 5 to 10 help people find it"
  fi
  has Dockerfile || used
}

if [ -n "$repository" ]; then
  look "$repository"
  exit
fi
gh api --paginate "orgs/$owner/repos?type=public&per_page=100" --jq '.[] | select(.archived or .fork | not) | .name' >repositories
[ -s repositories ]
missed=
while read -r repository; do
  # A process of its own, so that a wrong answer of GitHub ends only this one. Asked once more.
  one() { bash "$here/look.sh" "$owner" "$repository" >lines </dev/null; }
  if one || { sleep 20 && one; }; then cat lines; else missed="$missed $repository"; fi
done <repositories
echo "looked at $(wc -l <repositories) repositories" >&2
[ -z "$missed" ] || { echo "::error::These could not be looked at:$missed" >&2 && exit 1; }
