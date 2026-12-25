# ci

Checks and test versions for the repositories of [escarcelle](https://github.com/escarcelle).

A repository needs two short workflow files.

`.github/workflows/ci.yaml` checks every pull request and what the merge queue is about to merge:

```yaml
name: CI
on:
  pull_request:
  merge_group:
permissions:
  contents: read
concurrency:
  group: ci-${{ github.event.pull_request.number || github.sha }}
  cancel-in-progress: true
jobs:
  ci:
    uses: escarcelle/ci/.github/workflows/validate.yaml@<commit>
```

`.github/workflows/dev.yaml` publishes a test version after each merge into `dev`:

```yaml
name: Test version
on:
  push:
    branches: [dev]
permissions:
  contents: read
concurrency:
  group: test-version
jobs:
  publish:
    permissions:
      contents: write
      id-token: write
      packages: write
    uses: escarcelle/ci/.github/workflows/publish-dev.yaml@<commit>
```

Then `settings/apply.sh <repository>` sets the rules: merges go through the queue, a version once made stays, and only the publisher makes stable versions.

## What is checked

Only the parts a change touches: each Go module (tests, linter, known holes), shell scripts, and the image, which is built and then tried by the repository's own `tests/image.sh <image>`. A change to a workflow checks everything.

## Version numbers

- Before the first stable version: `v1.0.0-dev.1`, `-dev.2` and so on.
- After the stable `v1.2.0`: `v1.3.0-dev.1` and so on. A patch such as `v1.2.1` comes only from the branch `release/1.2`.
- A new main version of a Go module begins when its module path ends in `/v2`; that of an image with the input `start`.
- Each Go module in a folder of its own has its own numbers, `folder/v1.0.0-dev.1`.
- A change to tests, Markdown files or workflows alone makes no new version. A repository with neither a Go module nor an image, such as this one, is numbered as a whole, workflows included.

Test images are at `ghcr.io/escarcelle/dev/<repository>`, tagged with their number and `dev`.
