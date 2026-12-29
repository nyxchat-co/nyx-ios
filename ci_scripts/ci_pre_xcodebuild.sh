#!/bin/bash
# Xcode Cloud runs this before each xcodebuild. The machine that runs the tests has only the committed ci_scripts, and
# many tests read the source tree through #filePath: this puts the commit under test back in its place.
set -euo pipefail

[ "${CI_XCODEBUILD_ACTION:-}" = test-without-building ] || exit 0

CI_PRIMARY_REPOSITORY_PATH=$(cd "$(dirname "$0")/.." && pwd)
export CI_PRIMARY_REPOSITORY_PATH
curl -fsSL --retry 3 "https://codeload.github.com/nyxchat-co/nyx-ios/tar.gz/${CI_PULL_REQUEST_SOURCE_COMMIT:-$CI_COMMIT}" |
  tar -xz --strip-components 1 --exclude '*/ci_scripts' -C "$CI_PRIMARY_REPOSITORY_PATH"
"$CI_PRIMARY_REPOSITORY_PATH/ci_scripts/ci_post_clone.sh"
