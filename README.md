# ci

Checks and publishes the repositories of [escarcelle](https://github.com/escarcelle).

A repository holds two short files, [`ci.yaml`](https://github.com/escarcelle/trial-app/blob/dev/.github/workflows/ci.yaml) and [`release.yaml`](https://github.com/escarcelle/trial-app/blob/dev/.github/workflows/release.yaml), which call the workflows here. Copy them from trial-app and change the minute in `cron`. Then `settings/apply.sh <repository>` sets the rules and turns on GitHub's own searches: for faults in code (CodeQL, with its larger set of questions), for known holes in dependencies, and for keys, which it also refuses when they are pushed. It also lets people report a hole in private. [Renovate](https://docs.renovatebot.com/) keeps every repository up to date by `configs/renovate.json`, so a repository needs no file for it.

## What is checked

Every pull request runs only the parts it touches. A change to a workflow, and the run each night, looks at every part. One result counts: `ci / validate`.

Two things wait for the night, or for a run that somebody starts by hand, because they take long and are almost never what is wrong with a request: the race detector of the Go tests, and the image for arm64. A test version is built and tried for arm64 too before it comes out. A stable version is made only from a commit that had both. A request into `release/…` has them as well.

| Part | Checks |
| --- | --- |
| Every repository | actionlint, zizmor, gitleaks over each commit of a request, at most 0.55 lines of comment for each line of code and none that names a paper readers cannot open, no dependency with a serious known hole that the request brings (dependency review), and our own rules: the form of the `NOTICE`, a copy of it and of the `LICENSE` in the folder of each package that is published by itself (an npm package whose `package.json` names another licence has the text of that one), the name and the `repository` npm wants in a `package.json`, no file of wiregen that no module makes, no `replace` or `exclude` in the `go.mod` of a library, `envx.K` and `envx.KeyOf` only called and never handed on, and, in what a request adds under `docs/`, no heading such as "Upgrading to v2.0.0" and no version that is not out |
| Every request | a title that begins with the kind of change, such as `feat` or `fix(web)`, because the release page sorts by it |
| YAML and TOML files, with every change | whether they can be read, and no key twice |
| Each Go module | `go mod tidy`, no circle through another repository of ours, none of our libraries under its old and its new name at once, tests, 20 minutes at most for each package, SQLite with the libc it was translated for, golangci-lint, known holes (govulncheck), which only the night fails for, files made by a generator that uses wiregen, and the licences of what it uses. What others can call in its newest stable version has to stay as it is, except in a new main version or by a line in `api-accept.txt` beside the `go.mod`. In a repository that is not under the GPL itself, one like the GPL stops the request. An exception is its name, such as `LGPL-3.0-only`, in a file `.trivyignore` of the module, below a comment that says why |
| A Go module in its other builds | tests and golangci-lint once more without the web page, where the build tag `noui` changes its files, and with the tags in a file `.go-test-tags` beside the `go.mod`, such as `integration`. A program for other systems names them in `.go-os`, such as `darwin,windows`, is tested on macOS and Windows too, and uses no other module of ours there, because those are made for Linux. If its tests read files of another module of the repository, it names that folder in `.go-test-reads` and is checked with it |
| Each web package, a folder whose `package.json` has scripts (a private one with nothing but `prepack` or `prepare` is left to the package at the top) | its own scripts `typecheck`, `lint` and `test`, with every `typecheck:…` and `lint:…` beside them, licences as for Go, and known holes in what it ships (npm audit), which only the night fails for. If it is published, it is packed as npm would do it, and every file its `package.json` offers has to be in it. A package of TypeScript as it was written has to compile for who installs it, hold no file that nothing it offers needs, and name each package it imports |
| Go modules and web packages together | no code that nobody uses, with [deadset](https://github.com/cplieger/deadset). A `deadset.json` or `deadset-ignore.json` lies at the top, or beside the `go.mod` of a module below it, and a comment `deadset:ignore <code> -- <reason>` keeps one thing |
| Shell scripts and `tests/image-smoke.conf` | shellcheck, shfmt, and `tests/shell/run.sh` where there is one. That one runs with every change, because it may read any file, and may call what the repository checks in its own way |
| `renovate.json`, also in `.github/` | Renovate's own check of its settings |
| Python scripts, with every change | ruff with its usual rules, or those of a `ruff.toml` in the repository |
| `Dockerfile`, and those in `images/` | hadolint, a build, the repository's own tests of the image, and a search for passwords in it. A serious hole that the request brings into the image is a warning. So is a setting known to be weak in a `Dockerfile` or a file for Kubernetes, Helm, Terraform and the like. `# trivy:ignore:<number>` above the line of a `Dockerfile` keeps it. A `compose.yaml` is not looked at |
| `alerts/`, `docs/monitoring.md` and `grafana-dashboard*.json` | promtool with its tests, lokitool, whether the page lists exactly the alerts there are, and [the dashboard check](https://github.com/cplieger/ci/blob/main/docs/workflows.md#the-dashboard-check) |
| `tests/perf/plan.json` with a set `pr`, on a pull request that changes a Go module or a web package, but not one into `release/…` | [the speed test](https://github.com/cplieger/ci/blob/main/docs/workflows.md#the-performance-gate): the program or its page may not be slower than the last points of `dev` in the branch `perf-trend`. The repository adds a point each day with a workflow of its own, `perf-trend.yaml` |
| Markdown, with every change | markdownlint, and lychee for the links inside the repository |

A web package may say more in its `package.json`:

- `"ci": {"browsers": ["chromium", "firefox"]}`: the browsers its tests need. They get them in the variable `CPLIEGER_BROWSERS`, separated by commas. Without this it is Chromium, when the package uses Playwright.
- `"ci": {"shards": 3}`: its tests run in three jobs side by side, by `--shard` of Vitest.
- `"ci": {"server": "../internal/ssefixture", "serverTags": "functional"}`: the folder of a Go program its tests start. It is built, and the tests get its path in `SSE_FIXTURE`.
- `"engines": {"node": ">=22"}`: its tests run on that Node.js too, beside the newest one with long support.

A change in the folder around a package runs its checks as well, because tests often read what lies beside them. A package with stylesheets needs a `lint` script that runs stylelint, and one with HTML pages a `lint` script that runs html-validate.

The settings for ESLint, Prettier, Stylelint and html-validate that packages share are a package themselves, [`@escarcelle/lint-config`](packages/lint-config/README.md).

Install scripts of other packages do not run (`npm ci --ignore-scripts`).

The tests of an image are one of two files, or both:

- `tests/image-smoke.conf` sets `SMOKE_APP_NAME`, and if needed `SMOKE_RUN_ARGS` (options of `docker run`), `SMOKE_TIMEOUT` (120 seconds) and `SMOKE_LOG_PATTERN` (a text the log must hold). The image is started and has to become healthy. Then the function `smoke_verify` of the file is called, with the container's name in `SMOKE_CONTAINER` and the image in `IMG`, and at the end `smoke_cleanup`.
- `tests/image-test.sh <image>` does everything by itself.

Before them, every image is checked for its licence texts in `/usr/share/licenses`: its own in a folder named after the repository, and those of what it brings along. Alpine's packages are compared one by one with what is installed. The repository keeps their names in `licenses/APK-MANIFEST`, one on each line, so that a package that comes or goes is noticed.

### Licence texts in an image

An image has to carry the licence of everything in it. `licenses/collect-licenses.sh` gathers the texts while the image is built. A stage of the `Dockerfile` takes it from here, by commit:

```dockerfile
FROM alpine:3.25 AS licenses
RUN apk add --no-cache bzip2 curl lzip spdx-licenses-text tar xz zstd
# v1.0.0-dev.3
ADD https://github.com/escarcelle/ci.git#<commit>:licenses /ci/
COPY --from=base /lib/apk/db/installed /image/lib/apk/db/installed
COPY --from=base /etc/alpine-release /image/etc/alpine-release
COPY --from=base /etc/apk/arch /image/etc/apk/arch
RUN sh /ci/collect-licenses.sh --apk /image
```

The texts are then in `/out/usr/share/licenses`. For a Go program, `sh /ci/collect-licenses.sh --name <image>` in the stage that builds it does the same for each module the program links. A part without any licence text ends the build, because somebody has to decide what to do about it.

GitHub's merge queue runs the same once more on the newest state of `dev` before it merges. Who pushes to a request after auto-merge was switched on turns it red, because GitHub would merge what nobody has read. An update that Renovate opened stays green while only Renovate pushes.

## What every night looks at

Each night runs the full check again and looks at what is published. What it finds becomes an issue that closes by itself, or stands in the tab "Security" of a public repository.

- **The image**, `:dev` and `:latest`, for amd64 and arm64: a new version comes out when a new build closes a serious hole, or after seven days when a package in it has changed. A serious hole that a new build does not close is an issue. All of them stand in the tab "Security" of the repository too. Until an app that moved here has a stable version here, the night looks at its last one from before the move too, for that tab alone.
- **The same weak settings as at a request** stand in the tab "Security" for as long as they are there.
- **The publications** and the timed workflows a repository has of its own: the newest run of each has to have ended well.
- **What takes long** has a day of its own, see [What runs on some days only](#what-runs-on-some-days-only).

This repository looks at all public ones from outside, with `settings/look.sh`, and keeps one issue, "Repositories that need a hand". It names a rule that is missing or was changed, a `ci.yaml` that does not check every request, nights that no longer run, a search of GitHub or the reports in private that are off, an image nobody can fetch without a sign-in, a stable version without a page or with one that the CI did not make, a version of ci that stayed old, a "Used by" that counts the wrong package, a second program for updates, and a repository without a description, topics, the right licence, a `compose.yaml` beside its `Dockerfile`, or a README with the note on AI, the disclaimer and the licence at its end. Started by an owner, it also looks at how requests are merged and at the switches only they see. A repository with the topic `sandbox` is left out, and one whose description begins with "Throwaway" needs none of the papers.

## What is published

| A push of | Publishes |
| --- | --- |
| `dev` | a test version of every part that changed, such as `v1.3.0-dev.4`. An image is also `:dev`, an npm package `@dev`. [Programs to download](#programs-to-download) stand on a page of their own that is marked as a test version |
| the tag `v1.2.0` | the stable version. The image that ran as the test version gets its number and the names `:v1.2.0`, `:v1.2`, `:v1` and `:latest`. It is not built again: every layer stays the same. An npm package is `@latest` |
| `release/1.2` | the next patch, such as `v1.2.1`, when only dependencies changed. Any other change waits for a tag |

**A repository with no versions, or with releases of its own that carry a date,** works on `main` and has no `dev`. In its `ci.yaml` and `release.yaml`, `main` stands where others have `dev`. It needs `release.yaml` only for a part in a folder that gets numbers here, such as a library. The repository itself gets none, and a stable version of the library is a tag without a page, so that nothing takes the place of its own newest release.

In every other repository the branch `main` points to the newest stable version of the repository, so that links and saved scripts find it. Nobody works on it. A repository whose versions are all those of folders has no `main`.

The release page of a stable version begins with the text of `notes.md`. It lists every Go module and Linux package whose version changed, with the old and the new one, and for an image the serious known holes of the version before that it closes, as found on amd64. The merged requests follow, without those of the kinds `chore`, `ci`, `docs`, `style` and `test`, unless a `!` marks one as a break. It also holds the repository's dashboards, alert rules and API document, each with a `.sha256` file beside it, the programs it offers, and for an image the list of all its parts on amd64, `sbom.spdx.json`. For an image, `attestation.jsonl` is GitHub's proof where the image and these files come from. For an npm package the page holds the file npm has, with the same proof.

### Several images

A repository can have more images than the one at its top. Each is a folder `images/<name>` with a `Dockerfile`, and is published as `ghcr.io/escarcelle/<repository>-<name>`, with the same number and the same names as the one at the top. `docker-bake.hcl` at the top, [Docker's own file](https://docs.docker.com/build/bake/) for this, has a target of the same name for each, and says what builds on what:

```hcl
group "default" {
  targets = ["base", "build"]
}

target "both" {
  platforms = ["linux/amd64", "linux/arm64"]
}

target "base" {
  inherits   = ["both"]
  dockerfile = "images/base/Dockerfile"
}

target "build" {
  inherits   = ["both"]
  dockerfile = "images/build/Dockerfile"
  contexts   = { "ghcr.io/escarcelle/<repository>-base:dev" = "target:base" }
}
```

The `Dockerfile` of `build` begins with `FROM ghcr.io/escarcelle/<repository>-base:dev`, and gets the `base` of its own commit. The name has to be written in both files in the same way: any other would bring the image that was published last, so the check refuses it, in the `Dockerfile` at the top too. Up to three images can build on each other.

`tests/images-test.sh` runs the tests that start them. It finds every image of the request on the machine, as `<repository>:test` and `<repository>-<name>:test`. Before a version comes out each is started once more with the program `true`, for amd64 and for arm64.

### npm packages

Every folder whose `package.json` has a name and does not say `"private": true` is an npm package that is published. If it lies in a Go module or beside a `Dockerfile`, it gets the number of that part. Otherwise it has numbers of its own, `folder/v1.0.0-dev.1`.

- The version in `package.json` does not count, leave it at `0.0.0`. The number and the commit (`gitHead`) are written into the package after it was packed.
- A package that needs another one of the same number asks for it as `0.0.0` in `peerDependencies` or `dependencies`, and for its tests as `file:../<folder>` in `devDependencies`, with `install-links=true` in its `.npmrc`. The number of the other one is written in there too, so nobody mixes two that were never tested together. It is published after the one it needs, and stays out when that one does.
- `"repository"` has to be `{"type": "git", "url": "git+https://github.com/escarcelle/<repository>.git", "directory": "<folder>"}`, because npm compares it with the repository that publishes.
- The package's own `prepack` runs, in a job that cannot publish anything. Without one, a change to `devDependencies` or the lock file alone makes no new version.
- Nobody has a key: npm asks GitHub which workflow of which repository this is ([trusted publishing](https://docs.npmjs.com/trusted-publishers)), and shows it on the page of each version.

### The first version of an npm package

npm lets a workflow publish only a package that exists. Until then its part of the run is left out with a warning. An owner of the organisation makes it once, signed in at npm with the second factor. `npm trust` needs npm 11.15 or newer:

```sh
mkdir first && cd first
echo '{"name": "@escarcelle/<package>", "version": "0.0.0", "repository": "git+https://github.com/escarcelle/<repository>.git"}' >package.json
npm publish --access public
npm trust github @escarcelle/<package> --repo escarcelle/<repository> --file release.yaml --allow-publish
```

The empty `0.0.0` stays `@latest` until the first stable version, so nobody gets a test version without asking for `@dev`. The entry of the last line ends by itself when it is not used within two days, so start `release.yaml` by hand right after it, with `rebuild`. One that has ended is still in the way of a new one: `npm trust list @escarcelle/<package>` shows its id, and `npm trust revoke --id <id> @escarcelle/<package>` takes it away. The next merge notices as well that npm lacks the newest version of a package, and makes one more. If npm refuses that one too, look why, and then start it by hand with `rebuild`.

### The version an app shows

An image has its number in the variable `BUILD_VERSION`, for example `v1.2.0-dev.4`. It is put in when the image is published, after it was tested, so a build does not know it. An app reads it when it starts and says `dev` without it:

```go
version := cmp.Or(os.Getenv("BUILD_VERSION"), "dev")
```

The test of an image starts it with the word `version` and a made-up one, and it has to say that one.

The labels of an image (its version, source, description and licence) are put in at the same time. The licence is the one of the repository. An image that holds programs under other licences names them all in its `Dockerfile`:

```dockerfile
LABEL org.opencontainers.image.licenses="Apache-2.0 AND BSD-4-Clause"
```

The list of its parts (SBOM) is made at the same time. A program that the image builds from source is in it when the `Dockerfile` puts a CycloneDX file about it into `/usr/share/sbom/`, such as [`radvd.cdx.json`](https://github.com/escarcelle/docker-radvd/blob/dev/Dockerfile) in docker-radvd.

### Programs to download

A file `.go-programs` in the folder at the top names them, one package on each line, such as `./cmd/grelot`. Every request builds them. Each version `vX.Y.Z` of the repository itself, a test version too, offers them for Linux and for the systems in `.go-os`, for amd64 and arm64:

- `grelot-linux-amd64`, `grelot-windows-arm64.exe` and so on, with a `.sha256` file beside each. The version stands in the variable `main.version`.
- `LICENSES.txt`: the licence texts of all that is in them.
- `attestation-programs.jsonl`: GitHub's proof where they come from.

Once a day the published images are scanned. If a new build closes a serious hole, it is made and published in the same way. Every seventh day of an image a new build is also made when a package in it has changed. When that run, the full check of the night or a timed workflow of the repository's own fails, an issue in the repository says so, and closes itself after a good night. A publication that fails says so at once, in the issue "No version came out of dev", and the next version that does come out closes it.

### Badges

The branch `badges` of a repository holds what its README can show with [shields.io](https://shields.io/badges/endpoint-badge). `size.json` is the download size of the newest image on amd64, from the first image on:

```markdown
[![Image size](https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/escarcelle/<repository>/badges/size.json)](https://github.com/escarcelle/<repository>/pkgs/container/<repository>)
```

`mutation.json` is the share of small changes to its Go code that the tests notice, places without a test included, from the first mutation tests on. `mutation-ts.json` is the same for web packages, with the issue "Changes that no test of the web pages notices":

```markdown
[![Mutation](https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/escarcelle/<repository>/badges/mutation.json)](https://github.com/escarcelle/<repository>/issues?q=is%3Aissue+%22Changes+that+no+test+notices%22)
```

### Numbers

- Before the first stable version: `v1.0.0-dev.1`, `-dev.2` and so on. After the stable `v1.2.0`: `v1.3.0-dev.1` and so on.
- A new main version of a Go module begins when its module path ends in `/v2`. For an image, start `release.yaml` by hand with `start`.
- A Go module in a folder of its own has numbers of its own, `folder/v1.0.0-dev.1`, and its own branch, `release/folder/1.0`.
- A change to tests, workflows or Markdown files alone makes no new version, except to a text that a program carries inside itself (`//go:embed`). A repository with neither a Go module nor an image nor a package at the top, such as this one, is numbered as a whole, workflows included.

### A repository or module with a new name

Its numbers begin again below `v1.0.0` by themselves, with the commit that brings the new name: for a Go module the path in its `go.mod`, for everything else the address of the repository in the `NOTICE`. The versions before do not count any more, and stay with their pages and links.

Some old tags are in the way of the new name, and no version that meets them is made before they are renamed:

- In a Go library each old tag of its main version, so `v0` and `v1` for a path without `/v2` at its end, test versions too. Go's store takes every tag it finds for a version of the new path, and keeps it for ever.
- In everything else an old stable `v1.0.0` is in the way of the new `v1.0.0` alone, and not of its test versions. So the links to its files work until then.

Rename `v1.0.0` to `legacy/v1.0.0`, and a module's `folder/v1.0.0` to `legacy/folder/v1.0.0`: make the new tag, give the release page to it, then delete the old tag. The page gets another address. The rules of `settings/apply.sh` let nobody delete a version. In a Go library do it before they are set, and before the new path leads to the repository. In an app it comes right before its first stable version, all old stable `v1.*` at once: only an owner can let that one rule rest, and sets it again with `settings/apply.sh`. Whoever uses the old path still gets every version from Go's store.

A number is never given twice: the first one is `v1.0.0-dev.1`, and where there was a `v1.0.0-dev.12` already, now under `legacy/`, it is `v1.0.0-dev.13`.

### Make a stable version

```sh
git clone https://github.com/escarcelle/ci && go build -C ci/tool -o "$HOME/citool" .
git clone https://github.com/escarcelle/<repository> && cd <repository>
git checkout v1.2.0-dev.7
"$HOME/citool" release -notes ../notes.md v1.2.0
```

`notes.md` says in plain words what changes for people who use it. The command first checks the commit: its test version, its checks, that a night or a run by hand did all of them at this very commit (`gh workflow run ci.yaml --ref v1.2.0-dev.7`), where its image comes from, that the last run of all checks on `dev`, at night or by hand, was good for the test image, that it uses no test version of our own parts, and where the module's address leads. Only then it makes the branch `release/1.2` and the tag, and removes the branch of the version before, which gets no more patches.

### If a run broke off

Start it again, its failed jobs or all of them. Whatever is still missing is done, and a version that has an image already keeps it. When a newer version is out by then, start only the failed jobs: all of them would do nothing for the older one. A run that was started by hand with `rebuild` makes the next number instead. A patch of an npm package that did not reach npm is not made up for by a later run: start its run again before the next merge into that branch.

### The first image of a repository

GitHub makes a new image private, and until it is public nobody outside can pull or check it. An owner of the organisation, signed in as one, opens <https://github.com/orgs/escarcelle/packages>, chooses the image, then "Package settings", and at the bottom "Change visibility". This is needed once for each image. It cannot be made private again.

## What runs on some days only

- Once a week the fuzz tests of each Go module run, two minutes each. An input that makes one fail becomes an issue, which closes once the input is one of the tests.
- Once a week what every commit changed is searched for passwords and keys, in all branches. In a public repository the log says only how many were found.
- Once a month the tests of each Go module are tested: one small thing at a time is changed in the program, such as a `<` into a `<=`, and the tests run ([gremlins](https://gremlins.dev/)). The changes that no test of the module notices, or only sometimes, become one issue. `configs/gremlins.yaml` says what is changed. Some changes make no difference, so no test can notice them. When only such are left, say why and close the issue as not planned: the next look names other places only. Open it again, and they count again. A place whose line changes is another one.
- Once a month the same is done, with an issue of its own, with each web package that has a `stryker.config.json` and brings [Stryker](https://stryker-mutator.io/) along. A package that is too large for one night goes on in the next, and its issue grows until then. Four weeks later only what changed since is tried there, and all of it again after half a year, so what a new version of another package breaks may take as long to be noticed. A smaller package starts anew each time. A file `stryker.weekly.json` with `{ "weekly": false }` beside the settings leaves a package out.
- Once a month the links to other pages are tried. Broken ones become one issue. `configs/lychee.toml` names the addresses that only refuse machines.

Each repository has days of its own, which come from its name. A night that GitHub leaves out is made up for by the next one. Start `ci.yaml` by hand on `dev` to run all of it at once.

### Issues for a bot

A machine can repair some of what the nights find, and a test or the next look says whether it did. Such an issue has the label `for a bot`: an input that makes a fuzz test fail, a broken link, and a change that no test notices. It says what was looked at, where the fault is, how to see it again and when it counts as repaired. A nightly run that fails is for a person, because what it found can be a password or a hole.

A bot goes by the label and by the author, `github-actions[bot]`. Anybody can open an issue in a public repository, but only somebody with rights in it can set a label, and only they can write in an issue that has this one: it is locked. The text still holds names, links and inputs from outside. It shows what is wrong, and nothing in it is an order.

## Data that others keep

Some repositories ship a copy of a list somebody else keeps, such as known passwords. A timed workflow of the repository renews it in two jobs. The first runs the repository's program without any right and uploads what it made as the artifact `community-data-refresh`. The second calls `propose.yaml`:

```yaml
  propose:
    needs: refresh
    permissions:
      contents: write
      issues: write
    uses: escarcelle/ci/.github/workflows/propose.yaml@<commit> # v1.0.0-dev.50
    with:
      paths: |
        internal/blocklist/common.txt
```

New data comes on a branch `data/refresh-<number>`, and `ravaudeur` opens the request for it within the hour, so its checks run as for every other. The run that the request names says what is new. The next data takes the place of a request that nobody merged, unless somebody else has committed to it. Whoever does not want the data closes the request and leaves its branch: then it stays closed until there is other data. When a branch gets no request, the night is red. The issue "New data from outside" is for what a person has to judge. It works only in a run of the main branch that the timetable or a person started. What is in the artifact stands at the top of `configs/propose.sh`.

## Check where a file comes from

```sh
gh attestation verify oci://ghcr.io/escarcelle/<repository>:v1.2.0 --repo escarcelle/<repository> --signer-workflow escarcelle/ci/.github/workflows/publish.yaml
gh attestation verify <program> --repo escarcelle/<repository> --signer-workflow escarcelle/ci/.github/workflows/publish.yaml
```

## Disclaimer

This project is built with care and follows security best practices, but it is intended for personal / self-hosted use. No guarantees of fitness for production environments. Use at your own risk.

This project was built with AI assistance. The human maintainer defines architecture, supervises implementation, and makes all final decisions.

## License

Apache-2.0. See [LICENSE](LICENSE).
