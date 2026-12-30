#!/bin/bash
# Xcode Cloud runs this before each xcodebuild. The machine that runs the tests has only the committed ci_scripts, and
# many tests read the source tree through #filePath: this puts the commit under test back in its place.
set -euo pipefail

[ "${CI_XCODEBUILD_ACTION:-}" = test-without-building ] || exit 0

CI_PRIMARY_REPOSITORY_PATH=$(cd "$(dirname "$0")/.." && pwd)
export CI_PRIMARY_REPOSITORY_PATH
# The tests of a pull request are built from its merge into the target branch, so the sources are that merge too
ref=${CI_PULL_REQUEST_NUMBER:+refs/pull/$CI_PULL_REQUEST_NUMBER/merge}
ref=${ref:-$CI_COMMIT}
echo "Sources: $ref (CI_COMMIT $CI_COMMIT, source ${CI_PULL_REQUEST_SOURCE_COMMIT:-none}, target ${CI_PULL_REQUEST_TARGET_COMMIT:-none})"
curl -fsSL --retry 3 "https://codeload.github.com/nyxchat-co/nyx-ios/tar.gz/$ref" |
  tar -xz --strip-components 1 --exclude '*/ci_scripts' -C "$CI_PRIMARY_REPOSITORY_PATH"
"$CI_PRIMARY_REPOSITORY_PATH/ci_scripts/ci_post_clone.sh"
