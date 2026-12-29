#!/bin/bash
# Xcode Cloud runs this after it cloned the repository: it adds what the repository does not hold.
set -euo pipefail

cd "$CI_PRIMARY_REPOSITORY_PATH"
cp Config/Production.xcconfig Config/Mediator.xcconfig
scripts/navia/fetch.sh --release "$(sed -n 's/^source=release://p' Vendor/Navia/navia.lock)"
