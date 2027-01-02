#!/usr/bin/env bash
# look.sh <organisation> [<repository>]: looks at each public repository from outside, or at one,
# and prints a line for whatever needs a hand. It sees what everybody sees. Started by an owner
# it also looks at what only an owner sees: how requests are merged, who may go around a rule,
# whether Actions and the search for keys are on. It ends with an error when it could not look
# at all of them, after the lines of the others.
set -euo pipefail
owner=$1 repository=${2:-} here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "$(mktemp -d)"

say() { echo "- [$repository](https://github.com/$owner/$repository): $*"; }
get() { gh api "repos/$owner/$repository${1:+/$1}" "${@:2}"; }
has() { grep -qxF -- "$1" files; }
there() { # <path>: is there such a thing? Another answer than yes or no ends the look
  get "$1" --silent 2>why || { grep -q 'HTTP 404' why || { cat why >&2 && exit 1; } && return 1; }
}
hours() { echo $((($(date +%s) - $(date -d "$1" +%s)) / 3600)); }

rules() {
  local id file
  get 'rulesets?includes_parents=false' --jq '.[].id' >ids
  : >have
  : >ours
  while read -r id; do get "rulesets/$id" >>have; done <ids
  for file in "$here"/*.json; do
    [ "$repository ${file##*/}" != 'unraid-templates stable-versions.json' ] || continue # as in apply.sh
    jq -r .name "$file" >>ours
    # GitHub adds settings of its own. Those of the file have to be there as they are, but
    # for the number of whoever may go around a rule, which it does not tell for the owners.
    jq -s --slurpfile want "$file" '
      def fits($w):
        if $w | type == "object" then . as $h | all($w | keys[]; . as $k | $h[$k] | fits($w[$k]))
        elif $w | type == "array" then . as $h | type == "array" and length == ($w | length) and all($w[]; . as $x | any($h[]; fits($x)))
        else . == $w end;
      (if any(has("bypass_actors")) then $want[0] | del(.bypass_actors[].actor_id) else $want[0] | del(.bypass_actors) end) as $want | any(.[]; fits($want))' have >same
    [ "$(cat same)" = true ] || say "the rule \"$(jq -r .name "$file")\" is missing or was changed. \`settings/apply.sh $repository\` sets it again"
  done
  jq -r .name have >theirs
  while read -r id; do
    grep -qxF -- "$id" ours || say "it has a rule that is not ours, \"$id\". \`settings/apply.sh $repository\` takes it away"
  done <theirs
}

nights() {
  local night url pin
  get 'actions/workflows?per_page=100' --paginate --jq '.workflows[]' >workflows
  jq -r 'select(.state == "disabled_inactivity") | .html_url' workflows >off
  while read -r url; do say "GitHub switched timed runs off. The button on that page switches them on again: $url"; done <off
  get git/trees/HEAD:.github/workflows --jq '.tree[].path' >flows 2>why || grep -q 'HTTP 404' why || { cat why >&2 && return 1; }
  if ! grep -qx ci.yaml flows; then
    say 'nothing is checked in it, because it has no .github/workflows/ci.yaml'
  else
    get contents/.github/workflows/ci.yaml -H 'Accept: application/vnd.github.raw' >ci
    if ! grep -qE 'uses: (escarcelle/ci|\$)/\.github/workflows/validate\.yaml' ci || ! grep -qE '^  pull_request:' ci || ! grep -qE '^  merge_group:' ci || grep -qE '^ +paths' ci; then
      say 'its .github/workflows/ci.yaml does not check every request, and again in the merge queue. Copy the one of trial-app'
    fi
    pin=$(sed -nE 's#.*uses: escarcelle/ci/\.github/workflows/validate\.yaml@([0-9a-f]{40}).*#\1#p' ci | head -1)
    if [ -n "$pin" ] && [ "$(hours "$(gh api "repos/escarcelle/ci/commits/$pin" --jq .commit.committer.date)")" -gt $((21 * 24)) ]; then
      say 'the version of ci it uses is more than three weeks old. Renovate raises it each week, so look at its requests'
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
  # Where there is no dev, a version of a library has no page beside the releases of the repository.
  if [ ! -s stable ] || [ "$(jq -r .default_branch about)" = main ]; then return 0; fi
  get 'releases?per_page=100' --paginate --jq '.[] | "\(.tag_name)\t\(.author.login)"' >releases
  cut -f1 releases >pages
  while read -r tag; do
    grep -qxF -- "$tag" pages || say "the stable version \`$tag\` has no page"
  done <stable
}

by_hand() {
  local tag
  tag=$(sort -V stable | tail -1)
  if [ -n "$tag" ] && [ -f pages ] && grep -qxF -- "$tag" pages && ! grep -qxF -- "$tag"$'\tgithub-actions[bot]' releases; then
    say "the page of its newest stable version \`$tag\` was not made by the CI, so nobody knows what was checked"
  fi
}

image() {
  local more="" name
  grep -q $'\trefs/tags/v' tags || return 0
  if has docker-bake.hcl; then
    more=$(get 'git/trees/HEAD?recursive=1' --jq '.tree[] | select(.type == "blob").path | capture("^images/(?<name>[^/]+)/Dockerfile$") | "-\(.name)"')
  fi
  for name in "" $more; do fetch "$repository$name" || return 1; done
}

fetch() { # <package>
  local token code pause
  # One "not found" of the registry counts for nothing: it says so now and then of what is there.
  for pause in 0 10 30; do
    sleep "$pause"
    token=$(curl -sS --retry 5 "https://ghcr.io/token?scope=repository:$owner/$1:pull" | jq -r '.token // ""')
    code=$(curl -sS --retry 5 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $token" \
      -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json' "https://ghcr.io/v2/$owner/$1/manifests/dev")
    [ "$code" != 200 ] || break
  done
  case $code in
    200) ;;
    401 | 403 | 404) say "nobody can fetch \`ghcr.io/$owner/$1:dev\` without a sign-in ($code). Either there is none yet, or it is private, as each new one is until somebody makes it public: https://github.com/orgs/$owner/packages/container/$1/settings" ;;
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

# The words every README of ours ends with, and what else a repository carries for people.
papers() {
  get contents/README.md -H 'Accept: application/vnd.github.raw' >readme
  tr -s '[:space:]' ' ' <readme >words
  grep -qF 'This project was built with AI assistance. The human maintainer defines architecture, supervises implementation, and makes all final decisions.' words \
    || say 'its README does not say that it was built with AI assistance. Copy the sentence of another one'
  # The repository with the texts for all others is no program.
  if [ "$repository" != .github ]; then
    grep -qF 'it is intended for personal / self-hosted use. No guarantees of fitness for production environments. Use at your own risk.' words \
      || say 'its README does not say what it is meant for. Copy the section "Disclaimer" of another one'
    [ "$(grep '^## ' readme | tail -1 | tr -d '\r')" = '## License' ] || say 'the last section of its README is not "License"'
  fi
}

licence() {
  local want
  case $repository in
    senechal | senechal-kiro) want=MPL-2.0 ;;
    forge-scout | manade | plex-exporter | plex-language-sync | potence | seadex-scout | tocsin) want=GPL-3.0 ;;
    grelot | marotte | trouvere) want=AGPL-3.0 ;;
    *) want=Apache-2.0 ;;
  esac
  [ "$(jq -r '.license.spdx_id // "none"' about)" = "$want" ] || say "GitHub finds the licence $(jq -r '.license.spdx_id // "none"' about) in it, and it should be $want"
}

# Two files that make work: one asks a person to read each request, also those of Renovate, and
# one starts a second program beside Renovate.
robots() {
  local file
  get git/trees/HEAD:.github --jq '.tree[].path' >dotgithub 2>why || grep -q 'HTTP 404' why || { cat why >&2 && return 1; }
  if grep -qxE 'dependabot\.ya?ml' dotgithub; then say 'its .github/dependabot.yml starts a second program for updates beside Renovate. Take it out'; fi
  # GitHub reads the first of the places it can lie in.
  if grep -qx CODEOWNERS dotgithub; then file=.github/CODEOWNERS; elif has CODEOWNERS; then file=CODEOWNERS; else return 0; fi
  get "contents/$file" -H 'Accept: application/vnd.github.raw' >codeowners
  if sed 's/#.*//' codeowners | awk '$1 == "*" { last = $0 } END { exit last !~ /@/ }'; then say "its $file asks somebody to read every request, also those of Renovate"; fi
}

# Only an owner gets these answers.
switches() {
  [ "$(jq 'has("allow_squash_merge")' about)" = true ] || return 0
  [ "$(jq -c '[.allow_squash_merge, .allow_merge_commit, .allow_rebase_merge, .allow_auto_merge, .delete_branch_on_merge, .squash_merge_commit_title, .squash_merge_commit_message, .allow_update_branch, .web_commit_signoff_required]' about)" = '[true,false,false,true,true,"PR_TITLE","PR_BODY",false,false]' ] \
    || say "requests are merged in another way than elsewhere. \`settings/apply.sh $repository\` sets it again"
  [ "$(jq -c '.security_and_analysis | [.secret_scanning.status, .secret_scanning_push_protection.status, .dependabot_security_updates.status]' about)" = '["enabled","enabled","disabled"]' ] \
    || say "the search for keys is off, or GitHub opens updates beside Renovate. \`settings/apply.sh $repository\` sets it again"
  get actions/permissions >actions
  [ "$(jq .enabled actions)" = true ] || say "Actions is off. \`settings/apply.sh $repository\` switches it on"
  get actions/permissions/workflow >token
  [ "$(jq -c '[.default_workflow_permissions, .can_approve_pull_request_reviews]' token)" = '["read",false]' ] || say 'a job may write or approve requests without saying so, see the settings of Actions'
  there vulnerability-alerts || say "GitHub does not tell known holes in what it uses. \`settings/apply.sh $repository\` switches it on"
}

look() {
  local topics
  repository=$1
  get '' >about
  # A place where the tests of a program make and break things on purpose.
  [ "$(jq '.topics | index("sandbox")' about)" = null ] || return 0
  [ "$(jq -c '[.has_issues, .has_wiki, .has_projects, .has_discussions]' about)" = '[true,false,false,false]' ] \
    || say "it has a wiki, projects or discussions, or no issues. \`settings/apply.sh $repository\` sets it as elsewhere"
  # A repository without versions, or with some of its own, has no dev and works on main.
  [ "$(jq -r .default_branch about)" = dev ] || ! there branches/dev || say "people see the branch \`$(jq -r .default_branch about)\` first, and not \`dev\`"
  get private-vulnerability-reporting >reports
  [ "$(jq .enabled reports)" = true ] || say "nobody can report a hole in private. \`settings/apply.sh $repository\` switches it on"
  get "branches/$(jq -r .default_branch about)" >branch
  [ "$(jq .protection.enabled branch)" != true ] || say "beside our rules it has an old branch protection. \`settings/apply.sh $repository\` takes it away"
  rules
  nights
  versions
  get git/trees/HEAD --jq '.tree[].path' >files
  ! has Dockerfile || image
  has README.md || say 'it has no README.md'
  licence
  robots
  switches
  case $(jq -r '.description // ""' about) in
    Throwaway*) return ;; # nobody is to find it
    '') say 'it has no description' ;;
  esac
  ! has README.md || papers
  ! has Dockerfile || has compose.yaml || say 'it has no compose.yaml, the example for people who run its image'
  by_hand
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
