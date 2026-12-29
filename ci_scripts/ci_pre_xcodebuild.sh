#!/bin/bash
# Xcode Cloud runs this before each xcodebuild. Tests run on a machine that has only ci_scripts of the repository, and
# many of them read the source tree through #filePath: ci_post_clone.sh packed it, this puts it back in its place.
set -euo pipefail

if [ "${CI_XCODEBUILD_ACTION:-}" = test-without-building ]; then
  mkdir -p "$CI_PRIMARY_REPOSITORY_PATH"
  tar -xzf sources.tgz -C "$CI_PRIMARY_REPOSITORY_PATH"
fi
