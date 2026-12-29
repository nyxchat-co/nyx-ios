#!/bin/bash
# Xcode Cloud runs this after each xcodebuild; an archive that fails the checks is not delivered.
set -euo pipefail

if [ -n "${CI_ARCHIVE_PATH:-}" ]; then
  ./check_archive.sh "$CI_ARCHIVE_PATH/Products/Applications/Nyx.app"
fi
