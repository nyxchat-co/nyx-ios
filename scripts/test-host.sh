#!/bin/bash

# Runs `swift test` on the host (macOS) for every package that builds there: NyxCore and NyxLogic.
# Neither depends on Navia, GRDB or an iOS-only framework, so the script needs no Navia build and
# no network. NyxKit builds for iOS only; its tests run on the simulator (`xcodebuild test`).
#
# Usage: scripts/test-host.sh [swift test arguments]
#
# The arguments, such as `--filter NyxDomainTests`, go to `swift test` of each package. Every
# package runs even when an earlier one fails; the script exits 1 when any did.
#
# NyxLogic's tests read the strings of the app, which Xcode compiles from the string catalog
# (`.xcstrings`) of NyxL10n into one `.lproj` folder per language. SwiftPM's own build copies the
# catalog as it is, so every text would be its key: the script compiles the catalog with the tool
# Xcode uses and puts the folders into the built resource bundle before it runs the tests.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# Builds NyxLogic's tests and compiles the string catalog into its built NyxL10n bundle. Each step
# returns 1 itself: the function runs in an `if`, where `set -e` does not stop it.
build_logic() {
    local package="$REPO_ROOT/Packages/NyxLogic"
    local catalog="$package/Sources/NyxL10n/Resources/Localizable.xcstrings"
    local bin bundle compiled
    [ -f "$catalog" ] || { echo "$catalog is missing" >&2; return 1; }

    (cd "$package" && swift build --build-tests) || return 1
    bin="$(cd "$package" && swift build --show-bin-path)" || return 1
    bundle="$bin/NyxLogic_NyxL10n.bundle"
    [ -d "$bundle" ] || { echo "$bundle was not built" >&2; return 1; }

    compiled="$(mktemp -d)" || return 1
    xcrun xcstringstool compile "$catalog" --output-directory "$compiled" || return 1
    ls -d "$compiled"/*.lproj > /dev/null 2>&1 \
        || { echo "xcstringstool compiled no language of $catalog" >&2; return 1; }
    rm -rf "$bundle"/*.lproj
    cp -R "$compiled"/*.lproj "$bundle/" || return 1
    rm -rf "$compiled"
}

status=0

echo "== NyxCore"
(cd "$REPO_ROOT/Packages/NyxCore" && swift test "$@") || status=1

echo "== NyxLogic"
if build_logic; then
    (cd "$REPO_ROOT/Packages/NyxLogic" && swift test --skip-build "$@") || status=1
else
    status=1
fi

if [ "$status" -ne 0 ]; then
    echo "FAIL: the host tests failed" >&2
fi
exit "$status"
