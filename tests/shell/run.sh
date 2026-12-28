#!/usr/bin/env bash
# Runs every test in this folder, each in a shell of its own.
set -euo pipefail
cd "$(dirname "$0")"
for t in ./*_test.sh; do
  echo "== $t"
  bash "$t"
done
