#!/bin/bash
# Xcode Cloud runs this after it cloned the repository: it adds what the repository does not hold.
set -euo pipefail

cd "$CI_PRIMARY_REPOSITORY_PATH"
cp Config/Production.xcconfig Config/Mediator.xcconfig
scripts/navia/fetch.sh --release "$(sed -n 's/^source=release://p' Vendor/Navia/navia.lock)"

# For ci_pre_xcodebuild.sh; a release (a tag) runs no tests.
if [ -z "${CI_TAG:-}" ]; then
  sources=$(mktemp)
  tar -czf "$sources" --exclude ./.git --exclude ./ci_scripts .
  mv "$sources" ci_scripts/sources.tgz
fi
