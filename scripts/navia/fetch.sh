#!/bin/bash

# Installs the Navia libraries for iOS and their Swift bindings, all from one Navia build, where
# Packages/NaviaBindings expects them:
#
# - Vendor/Navia/navia_coreFFI.xcframework: the static core XCFramework (gitignored)
# - Packages/NaviaBindings/Sources/Navia/navia_core.swift: the UniFFI Swift bindings of the core
#   (gitignored), with a `// swift-format-ignore-file` line on top so the format gate skips
#   generated code
# - Vendor/Navia/navia_torFFI.xcframework: the dynamic XCFramework of navia-tor, for anonymous
#   whistles (gitignored)
# - Packages/NaviaBindings/Sources/NaviaTor/navia_tor.swift: its UniFFI Swift bindings (gitignored),
#   with the same swift-format-ignore-file line
# - Vendor/Navia/NaviaPT.xcframework: the static XCFramework of go-pt, the Snowflake and webtunnel
#   transports (gitignored); it has no Swift file
# - Vendor/Navia/navia.installed: the build installed, with the SHA-256 of each library slice
#   (gitignored); NaviaInstallTests checks the installed files against it, and it against the lock
# - Vendor/Navia/navia.lock: the build pinned (committed)
#
# Usage:
#   scripts/navia/fetch.sh --release <version>
#       Downloads the iOS assets of the nyxchat-co/navia release v<version> with curl and reads
#       the tag's commit with git ls-remote, so it needs neither gh nor a login (2.2.0 is the
#       first release that has the navia-tor and go-pt files). The lock records the commit of the
#       release's tag and the source release:<version>. NAVIA_REPO and NAVIA_RELEASE_BASE override
#       where the release comes from (the base holds <tag>/<asset>, and may be a file:// directory).
#   scripts/navia/fetch.sh --prebuilt <dir> --commit <sha>
#       <dir> is the output of navia's scripts/build-xcframework.sh and
#       scripts/build-tor-xcframework.sh (a navia checkout's ios/build), built from navia commit
#       <sha>, which that checkout has; NaviaPT is the checkout's go-pt/build/ios/NaviaPT.xcframework
#       (scripts/build-pt-ios.sh), which the script zips itself as navia's PR validation zips it,
#       so a NaviaPT zip left in that directory is never read. The script cannot tell which
#       commit built a directory, so it asks, and refuses a navia_core.swift or navia_tor.swift
#       other than the commit's ios/Navia/Generated and ios/NaviaTor/Generated ones.
#   scripts/navia/fetch.sh --local <navia checkout>
#       Runs the checkout's scripts/build-xcframework.sh, scripts/build-tor-xcframework.sh and
#       scripts/build-pt-ios.sh (zipping NaviaPT as navia's PR validation does), then installs
#       the result. The lock records the checkout's HEAD, with "-dirty" when the checkout has
#       uncommitted changes.
#   scripts/navia/fetch.sh --artifact <run-id>
#       Downloads the navia-ios-spm artifact of that nyxchat-co/navia workflow run with gh, for CI.
#       This is the only mode that still uses gh: it is for maintainers, who have it logged in.
#       The run has to have succeeded, as a PR Validation run or a push run on main. The lock
#       records the commit named by the artifact's navia_commit file, or, for a push run without
#       one, the run's head commit. A PR Validation run without that file is refused: it builds
#       the pull request merged into main, not the head commit the run names.
#
# --prebuilt and --local audit the commit's rust/Cargo.lock with cargo audit, under navia's own
# ignore list rust/.cargo/audit.toml, and refuse a build whose dependencies have advisories that
# list does not ignore. With CARGO_NET_OFFLINE=true, the audit uses the advisory database already
# fetched. --release and --artifact have no Cargo.lock to audit. navia audits rust/ only, so the
# rust-tor/ and go-pt/ dependencies are not audited here.
#
# A build of what navia.lock pins (the same navia commit, bindings, uniffi versions and contract
# versions) leaves navia.lock as it is. Every mode installs only a build of what navia.lock pins,
# and not a build of a dirty checkout (--locked, the default, says it out loud). Only
# --update-lock installs any other build and rewrites navia.lock to it: a swapped release asset
# never reaches a build without a person asking for a new lock. The zip
# checksums are compared only for --release of the release the lock names (source release:<version>):
# the published zips are fixed bytes, so a release whose zips differ from the lock's checksums was
# replaced after the lock was written. For any other build they are not compared: a rebuild of the
# same commit zips other timestamps and paths, so only the zips the lock was written from have the
# lock's checksums.
#
# Every mode reads the eight files of one build: for the core and for navia-tor each
# <name>.xcframework.zip, its SwiftPM checksum <name>.xcframework.zip.checksum and the Swift
# bindings (navia_core.swift, navia_tor.swift), and NaviaPT.xcframework.zip with its checksum. It
# refuses the build, and changes nothing in this repository, when a zip does not match its
# checksum, or when the UniFFI contract version and API checksums that navia_core.swift or
# navia_tor.swift expects differ from the ones a library slice in its zip returns: such a pair
# stops the app at its first Navia call with "UniFFI API checksum mismatch". Those checksums cover
# the signatures of functions, methods and constructors, where a record or an enum appears by its
# name only, so Swift bindings whose records or enums differ from the library's (a field added,
# fields or variants reordered) pass this check. That the files come from one build rests on where
# they come from: --local builds them in one run, an artifact is the upload of one CI job, a
# release is the upload of one such artifact, and a --prebuilt directory is one run's output.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
VENDOR_DIR="$REPO_ROOT/Vendor/Navia"
BINDINGS_DIR="$REPO_ROOT/Packages/NaviaBindings/Sources/Navia"
TOR_BINDINGS_DIR="$REPO_ROOT/Packages/NaviaBindings/Sources/NaviaTor"
LOCK="$VENDOR_DIR/navia.lock"
INSTALLED="$VENDOR_DIR/navia.installed"

# The three XCFrameworks, each as a zip with its SwiftPM checksum; the core and navia-tor also
# have the Swift bindings. The library of a slice sits in the slice directory of the XCFramework.
XCFRAMEWORK="navia_coreFFI.xcframework"
ZIP="$XCFRAMEWORK.zip"
CHECKSUM_FILE="$ZIP.checksum"
SWIFT_FILE="navia_core.swift"
LIBRARY="libnavia_core.a"
TOR_XCFRAMEWORK="navia_torFFI.xcframework"
TOR_ZIP="$TOR_XCFRAMEWORK.zip"
TOR_CHECKSUM_FILE="$TOR_ZIP.checksum"
TOR_SWIFT_FILE="navia_tor.swift"
TOR_LIBRARY="navia_torFFI.framework/navia_torFFI"
PT_XCFRAMEWORK="NaviaPT.xcframework"
PT_ZIP="$PT_XCFRAMEWORK.zip"
PT_CHECKSUM_FILE="$PT_ZIP.checksum"
PT_LIBRARY="NaviaPT.framework/NaviaPT"
# What the Info.plist of each NaviaPT slice says after the install. gomobile writes MinimumOSVersion
# 100.0 and the bundle identifier NaviaPT, and Xcode embeds a stub of the framework in the app with
# that plist: a minimum OS above the app's and an identifier that is not reverse-DNS. The minimum OS
# is the app's IPHONEOS_DEPLOYMENT_TARGET; NaviaInstallTests checks it against the project.
PT_MINIMUM_OS="17.0"
PT_BUNDLE_ID="com.nyx.navia.pt"
# The files of the build directory (a navia checkout's ios/build) and the files that sit with the
# NaviaPT zip (go-pt/build/ios).
BUILD_FILES="$ZIP $CHECKSUM_FILE $SWIFT_FILE $TOR_ZIP $TOR_CHECKSUM_FILE $TOR_SWIFT_FILE"
PT_FILES="$PT_ZIP $PT_CHECKSUM_FILE"
# The navia files with the Swift bindings, the Rust lockfile and its audit ignore list.
NAVIA_SWIFT="ios/Navia/Generated/$SWIFT_FILE"
NAVIA_TOR_SWIFT="ios/NaviaTor/Generated/$TOR_SWIFT_FILE"
NAVIA_CARGO_LOCK="rust/Cargo.lock"
NAVIA_AUDIT_CONFIG="rust/.cargo/audit.toml"

NAVIA_REPO="${NAVIA_REPO:-nyxchat-co/navia}"
NAVIA_RELEASE_BASE="${NAVIA_RELEASE_BASE:-https://github.com/$NAVIA_REPO/releases/download}"
ARTIFACT="navia-ios-spm"
# The file of the artifact that names the commit the CI job built.
ARTIFACT_COMMIT_FILE="navia_commit"

# The lock values that say which build it pins; a build with the same values is a build of it.
PINNED_KEYS="navia_commit navia_core_swift_sha256 uniffi_version uniffi_contract_version navia_tor_swift_sha256 tor_uniffi_version tor_uniffi_contract_version"
# The lock values that identify the binaries of a release; a --release of the release the lock names
# has to match them too.
RELEASE_KEYS="xcframework_zip_checksum tor_xcframework_zip_checksum pt_xcframework_zip_checksum"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

usage() {
    cat << EOF
Usage:
  scripts/navia/fetch.sh --release <version>
  scripts/navia/fetch.sh --prebuilt <dir> --commit <sha>
  scripts/navia/fetch.sh --local <navia checkout>
  scripts/navia/fetch.sh --artifact <run-id>
A build installs only if it is a build of what Vendor/Navia/navia.lock pins (--locked, the default).
Add --update-lock to install another build and write Vendor/Navia/navia.lock to it.
EOF
}

MODE=""
MODE_ARG=""
COMMIT=""
LOCKED=true
LOCKED_FLAG=false
UPDATE_LOCK=false
while [ $# -gt 0 ]; do
    case "$1" in
        --release | --prebuilt | --local | --artifact)
            [ -z "$MODE" ] || fail "pass one of --release, --prebuilt, --local and --artifact"
            [ $# -ge 2 ] || fail "$1 needs an argument"
            MODE="${1#--}"
            MODE_ARG="$2"
            shift 2
            ;;
        --commit)
            [ $# -ge 2 ] || fail "--commit needs an argument"
            COMMIT="$2"
            shift 2
            ;;
        --locked)
            LOCKED_FLAG=true
            shift
            ;;
        --update-lock)
            UPDATE_LOCK=true
            shift
            ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            usage >&2
            exit 2
            ;;
    esac
done
if [ -z "$MODE" ]; then
    usage >&2
    exit 2
fi
if $UPDATE_LOCK; then
    [ "$LOCKED_FLAG" = true ] && fail "--locked and --update-lock exclude each other"
    LOCKED=false
fi
if [ -n "$COMMIT" ] && [ "$MODE" != prebuilt ]; then
    fail "--commit goes with --prebuilt only; --local, --release and --artifact know their commit"
fi

for tool in swift unzip shasum xcrun git; do
    command -v "$tool" > /dev/null 2>&1 || fail "$tool not found"
done
[ -x /usr/libexec/PlistBuddy ] || fail "PlistBuddy not found (/usr/libexec/PlistBuddy)"
xcrun --find llvm-objdump > /dev/null 2>&1 || fail "llvm-objdump not found (xcrun --find llvm-objdump)"

# Everything is staged here first, on the volume of Vendor/Navia so the install is a rename.
# Vendor/Navia/* is gitignored apart from navia.lock.
mkdir -p "$VENDOR_DIR"
STAGING="$(mktemp -d "$VENDOR_DIR/.fetch.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT

# A clean checkout's HEAD, or HEAD with "-dirty" when tracked or untracked files differ from it.
checkout_commit() {
    local checkout=$1 commit
    commit="$(git -C "$checkout" rev-parse HEAD)" || fail "$checkout is not a git checkout"
    if [ -n "$(git -C "$checkout" status --porcelain)" ]; then
        commit="$commit-dirty"
    fi
    echo "$commit"
}

# The Rust dependencies in <dir>/Cargo.lock against the RustSec advisory database, under the
# ignore list <dir>/.cargo/audit.toml, which cargo audit reads from its working directory.
audit_dependencies() {
    local dir=$1 what=$2
    command -v cargo > /dev/null 2>&1 || fail "cargo not found; it audits the Rust dependencies"
    cargo audit --version > /dev/null 2>&1 \
        || fail "cargo audit not found (cargo install cargo-audit); it audits the Rust dependencies"
    echo "Auditing the Rust dependencies of $what"
    if [ "${CARGO_NET_OFFLINE:-}" = true ]; then
        set -- --no-fetch
    else
        set --
    fi
    (cd "$dir" && cargo audit "$@" --file Cargo.lock) \
        || fail "the Rust dependencies of $what have advisories that its $NAVIA_AUDIT_CONFIG does not ignore; take a navia commit that fixes them"
}

# <source directory> <destination directory>: the NaviaPT zip and its SwiftPM checksum in the
# destination, zipped from the source's NaviaPT.xcframework the way navia's PR validation zips it.
# The destination may be the source; the zip and checksum there are replaced.
zip_pt() {
    local source_dir=$1 destination=$2
    command -v ditto > /dev/null 2>&1 || fail "ditto not found"
    mkdir -p "$destination"
    rm -f "$destination/$PT_ZIP" "$destination/$PT_CHECKSUM_FILE"
    (cd "$source_dir" && ditto -c -k --sequesterRsrc --keepParent "$PT_XCFRAMEWORK" "$destination/$PT_ZIP")
    swift package compute-checksum "$destination/$PT_ZIP" > "$destination/$PT_CHECKSUM_FILE"
}

# The file <name> of the artifact in <dir>, wherever the upload put it: the artifact holds files
# from ios/build and go-pt/build/ios, so it keeps their directories. Fails unless there is one.
find_artifact_file() {
    local dir=$1 name=$2 found
    found="$(find "$dir" -type f -name "$name")"
    [ -n "$found" ] && [ "$(grep -c . <<< "$found")" = 1 ] \
        || fail "the $ARTIFACT artifact holds $(grep -c . <<< "$found" || true) files named $name, expected 1"
    echo "$found"
}

# The file name of <name> among the assets of release <version>: navia_coreFFI.xcframework.zip is
# navia_coreFFI.xcframework-<version>.zip, navia_core.swift is navia_core-<version>.swift.
release_asset() {
    local name=$1 version=$2
    case "$name" in
        *.swift) echo "${name%.swift}-$version.swift" ;;
        *.xcframework.zip) echo "${name%.zip}-$version.zip" ;;
        *.xcframework.zip.checksum) echo "${name%.zip.checksum}-$version.zip.checksum" ;;
        *) fail "no release asset for $name" ;;
    esac
}

PT_DIR=""
case "$MODE" in
    release)
        [[ "$MODE_ARG" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "the release version $MODE_ARG is not <major>.<minor>.<patch>"
        command -v curl > /dev/null 2>&1 || fail "curl not found"
        TAG="v$MODE_ARG"
        TAG_REFS="$(GIT_TERMINAL_PROMPT=0 git ls-remote "https://github.com/$NAVIA_REPO.git" "refs/tags/$TAG^{}" "refs/tags/$TAG")" \
            || fail "cannot read the commit of $NAVIA_REPO tag $TAG"
        # An annotated tag lists its commit as <tag>^{}; a lightweight tag lists the commit itself.
        COMMIT="$(awk -v peeled="refs/tags/$TAG^{}" '$2 == peeled { print $1; found = 1 } END { if (!found) exit 1 }' <<< "$TAG_REFS" \
            || awk -v ref="refs/tags/$TAG" '$2 == ref { print $1 }' <<< "$TAG_REFS")"
        [[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || fail "tag $TAG of $NAVIA_REPO names no commit (found: ${COMMIT:-nothing})"
        DOWNLOAD="$STAGING/release"
        mkdir -p "$DOWNLOAD"
        for name in $BUILD_FILES $PT_FILES; do
            asset="$(release_asset "$name" "$MODE_ARG")"
            curl -fsSL --retry 3 -o "$DOWNLOAD/$asset" "$NAVIA_RELEASE_BASE/$TAG/$asset" \
                || fail "release $TAG of $NAVIA_REPO has no asset $asset (2.2.0 is the first release with the iOS files of navia-tor and go-pt)"
        done
        BUILD_DIR="$STAGING/release-build"
        mkdir -p "$BUILD_DIR"
        for name in $BUILD_FILES $PT_FILES; do
            asset="$(release_asset "$name" "$MODE_ARG")"
            [ -f "$DOWNLOAD/$asset" ] || fail "release $TAG of $NAVIA_REPO has no asset $asset (2.2.0 is the first release with the iOS files of navia-tor and go-pt)"
            mv "$DOWNLOAD/$asset" "$BUILD_DIR/$name"
        done
        PT_DIR="$BUILD_DIR"
        SOURCE="release:$MODE_ARG"
        ;;
    prebuilt)
        [ -d "$MODE_ARG" ] || fail "$MODE_ARG is not a directory"
        BUILD_DIR="$(cd "$MODE_ARG" && pwd)"
        [ -n "$COMMIT" ] || fail "--prebuilt needs --commit <sha>, the navia commit that built $MODE_ARG"
        FULL="$(git -C "$BUILD_DIR" rev-parse --verify --quiet "$COMMIT^{commit}" 2> /dev/null)" \
            || fail "$MODE_ARG is not in a navia checkout that has commit $COMMIT"
        COMMIT="$FULL"
        PT_SOURCE="$(git -C "$BUILD_DIR" rev-parse --show-toplevel)/go-pt/build/ios"
        [ -d "$PT_SOURCE/$PT_XCFRAMEWORK" ] || fail "$PT_SOURCE has no $PT_XCFRAMEWORK (navia's scripts/build-pt-ios.sh builds it)"
        PT_DIR="$STAGING/prebuilt-pt"
        zip_pt "$PT_SOURCE" "$PT_DIR"
        SOURCE="prebuilt"
        ;;
    local)
        for script in build-xcframework.sh build-tor-xcframework.sh build-pt-ios.sh; do
            [ -f "$MODE_ARG/scripts/$script" ] \
                || fail "$MODE_ARG is not a navia checkout with scripts/$script"
        done
        command -v ditto > /dev/null 2>&1 || fail "ditto not found"
        NAVIA_DIR="$(cd "$MODE_ARG" && pwd)"
        audit_dependencies "$NAVIA_DIR/rust" "$NAVIA_DIR"
        bash "$NAVIA_DIR/scripts/build-xcframework.sh"
        bash "$NAVIA_DIR/scripts/build-tor-xcframework.sh"
        bash "$NAVIA_DIR/scripts/build-pt-ios.sh"
        # Zipped the way navia's PR validation zips NaviaPT.
        PT_DIR="$NAVIA_DIR/go-pt/build/ios"
        [ -d "$PT_DIR/$PT_XCFRAMEWORK" ] || fail "$NAVIA_DIR/scripts/build-pt-ios.sh left no $PT_DIR/$PT_XCFRAMEWORK"
        zip_pt "$PT_DIR" "$PT_DIR"
        # After the builds, which rewrite the checkout's ios/Navia/Generated and
        # ios/NaviaTor/Generated: a build whose bindings differ from the committed ones is
        # recorded as dirty.
        COMMIT="$(checkout_commit "$NAVIA_DIR")"
        BUILD_DIR="$NAVIA_DIR/ios/build"
        SOURCE="local"
        ;;
    artifact)
        [[ "$MODE_ARG" =~ ^[0-9]+$ ]] || fail "the run id $MODE_ARG is not a number"
        command -v gh > /dev/null 2>&1 || fail "gh not found"
        RUN="$(gh run view "$MODE_ARG" -R "$NAVIA_REPO" \
            --json status,conclusion,event,headBranch,headSha,workflowName \
            --jq '[.status, .conclusion, .event, .headBranch, .headSha, .workflowName] | map(. // "") | join("|")')"
        IFS='|' read -r RUN_STATUS RUN_CONCLUSION RUN_EVENT RUN_BRANCH RUN_HEAD RUN_WORKFLOW <<< "$RUN"
        if [ "$RUN_STATUS" != completed ] || [ "$RUN_CONCLUSION" != success ]; then
            fail "run $MODE_ARG is ${RUN_STATUS:-of no status} (${RUN_CONCLUSION:-no conclusion}); take a run that succeeded"
        fi
        if [ "$RUN_EVENT" = pull_request ] && [ "$RUN_WORKFLOW" = "PR Validation" ]; then
            RUN_KIND="pull request"
        elif [ "$RUN_EVENT" = push ] && [ "$RUN_BRANCH" = main ]; then
            RUN_KIND="main"
        else
            fail "run $MODE_ARG is a \"$RUN_WORKFLOW\" run on $RUN_EVENT of $RUN_BRANCH; take a PR Validation run or a push run on main"
        fi
        DOWNLOAD="$STAGING/artifact"
        gh run download "$MODE_ARG" -R "$NAVIA_REPO" -n "$ARTIFACT" -D "$DOWNLOAD"
        BUILD_DIR="$STAGING/artifact-build"
        mkdir -p "$BUILD_DIR"
        for name in $BUILD_FILES $PT_FILES; do
            found="$(find_artifact_file "$DOWNLOAD" "$name")"
            cp "$found" "$BUILD_DIR/$name"
        done
        PT_DIR="$BUILD_DIR"
        COMMIT_FILES="$(find "$DOWNLOAD" -type f -name "$ARTIFACT_COMMIT_FILE")"
        [ "$(grep -c . <<< "$COMMIT_FILES" || true)" -le 1 ] \
            || fail "the $ARTIFACT artifact of run $MODE_ARG holds more than one $ARTIFACT_COMMIT_FILE file"
        if [ -n "$COMMIT_FILES" ]; then
            COMMIT="$(tr -d '[:space:]' < "$COMMIT_FILES")"
        elif [ "$RUN_KIND" = main ]; then
            COMMIT="$RUN_HEAD"
        else
            fail "the $ARTIFACT artifact of run $MODE_ARG has no $ARTIFACT_COMMIT_FILE file: PR Validation builds the pull request merged into main, so the run's head commit $RUN_HEAD is not the commit it built, and only the job can name that one"
        fi
        [[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || fail "run $MODE_ARG names no commit it built (found: ${COMMIT:-nothing})"
        SOURCE="artifact:$MODE_ARG"
        ;;
esac

for file in $BUILD_FILES; do
    [ -f "$BUILD_DIR/$file" ] || fail "$BUILD_DIR has no $file"
done
for file in $PT_FILES; do
    [ -f "$PT_DIR/$file" ] || fail "$PT_DIR has no $file"
done

# The commit's own files, for a --prebuilt directory: navia's CI keeps the committed bindings equal
# to the ones the commit builds, so bindings other than the commit's were not built from it.
if [ "$MODE" = prebuilt ]; then
    for pair in "$NAVIA_SWIFT:$SWIFT_FILE" "$NAVIA_TOR_SWIFT:$TOR_SWIFT_FILE"; do
        committed="${pair%%:*}"
        file="${pair##*:}"
        git -C "$BUILD_DIR" show "$COMMIT:$committed" > "$STAGING/committed.swift" 2> /dev/null \
            || fail "navia commit $COMMIT has no $committed"
        cmp -s "$STAGING/committed.swift" "$BUILD_DIR/$file" \
            || fail "$BUILD_DIR/$file is not the $committed of navia commit $COMMIT, so that commit did not build it"
    done
    mkdir -p "$STAGING/audit/.cargo"
    git -C "$BUILD_DIR" show "$COMMIT:$NAVIA_CARGO_LOCK" > "$STAGING/audit/Cargo.lock" 2> /dev/null \
        || fail "navia commit $COMMIT has no $NAVIA_CARGO_LOCK"
    if ! git -C "$BUILD_DIR" show "$COMMIT:$NAVIA_AUDIT_CONFIG" > "$STAGING/audit/.cargo/audit.toml" 2> /dev/null; then
        rm -f "$STAGING/audit/.cargo/audit.toml"
    fi
    audit_dependencies "$STAGING/audit" "navia commit $COMMIT"
fi

# 1. Each zip against its SwiftPM checksum.
check_zip() {
    local zip=$1 checksum_file=$2 expected actual
    expected="$(tr -d '[:space:]' < "$checksum_file")"
    actual="$(swift package compute-checksum "$zip")"
    [ "$actual" = "$expected" ] \
        || fail "$(basename "$zip") has checksum $actual, but $(basename "$checksum_file") says $expected"
    echo "$actual"
}

CHECKSUM="$(check_zip "$BUILD_DIR/$ZIP" "$BUILD_DIR/$CHECKSUM_FILE")"
TOR_CHECKSUM="$(check_zip "$BUILD_DIR/$TOR_ZIP" "$BUILD_DIR/$TOR_CHECKSUM_FILE")"
PT_CHECKSUM="$(check_zip "$PT_DIR/$PT_ZIP" "$PT_DIR/$PT_CHECKSUM_FILE")"

# 2. Each XCFramework out of its zip, without the AppleDouble files ditto adds under __MACOSX.
# <zip> <xcframework> <directory> <library path in a slice>: sets STAGED_XCFRAMEWORK to the
# unzipped XCFramework and LIBRARIES to the libraries of its slices.
unpack_xcframework() {
    local zip=$1 xcframework=$2 dir=$3 library=$4 candidate
    unzip -q "$zip" -x '__MACOSX/*' -d "$dir"
    STAGED_XCFRAMEWORK="$dir/$xcframework"
    [ -f "$STAGED_XCFRAMEWORK/Info.plist" ] || fail "$(basename "$zip") holds no $xcframework"
    LIBRARIES=()
    for candidate in "$STAGED_XCFRAMEWORK"/*/"$library"; do
        if [ -f "$candidate" ]; then
            LIBRARIES+=("$candidate")
        fi
    done
    [ ${#LIBRARIES[@]} -gt 0 ] || fail "$xcframework holds no $library"
}

# The slice of a library: its directory in the XCFramework, such as ios-arm64.
slice_of() {
    local library=$1 xcframework=$2 slice
    slice="${library#"$xcframework/"}"
    echo "${slice%%/*}"
}

unpack_xcframework "$BUILD_DIR/$ZIP" "$XCFRAMEWORK" "$STAGING/unzipped" "$LIBRARY"
STAGED_XCFRAMEWORK_CORE="$STAGED_XCFRAMEWORK"
LIBRARIES_CORE=("${LIBRARIES[@]}")
unpack_xcframework "$BUILD_DIR/$TOR_ZIP" "$TOR_XCFRAMEWORK" "$STAGING/unzipped-tor" "$TOR_LIBRARY"
STAGED_XCFRAMEWORK_TOR="$STAGED_XCFRAMEWORK"
LIBRARIES_TOR=("${LIBRARIES[@]}")
unpack_xcframework "$PT_DIR/$PT_ZIP" "$PT_XCFRAMEWORK" "$STAGING/unzipped-pt" "$PT_LIBRARY"
STAGED_XCFRAMEWORK_PT="$STAGED_XCFRAMEWORK"
LIBRARIES_PT=("${LIBRARIES[@]}")

# <xcframework directory>: sets the minimum OS version and the bundle identifier in the Info.plist
# of each NaviaPT.framework slice (see PT_MINIMUM_OS). The libraries are not touched.
normalise_pt_plists() {
    local plist count=0
    for plist in "$1"/*/NaviaPT.framework/Info.plist; do
        [ -f "$plist" ] || continue
        /usr/libexec/PlistBuddy -c "Set :MinimumOSVersion $PT_MINIMUM_OS" \
            -c "Set :CFBundleIdentifier $PT_BUNDLE_ID" "$plist" > /dev/null \
            || fail "cannot set the minimum OS version and bundle identifier in $plist"
        count=$((count + 1))
    done
    [ "$count" -gt 0 ] || fail "$PT_XCFRAMEWORK holds no NaviaPT.framework/Info.plist"
}
normalise_pt_plists "$STAGED_XCFRAMEWORK_PT"

# 3. The UniFFI contract of each Swift file against each library slice of its crate (navia_core,
# navia_tor), as sorted lines "contract_version <n>" and "<checksum function> <checksum>".

# <swift file> <crate>
swift_contract() {
    local swift=$1 crate=$2
    sed -n -E 's/^[[:space:]]*let bindings_contract_version = ([0-9]+)$/contract_version \1/p' "$swift"
    sed -n -E 's/^[[:space:]]*if \((uniffi_'"$crate"'_checksum_[A-Za-z0-9_]+)\(\) != ([0-9]+)\) \{$/\1 \2/p' "$swift"
}

# The checksum functions of a release build are `mov w0, #<checksum>; ret`, read here from the
# disassembly on stdin; anything else prints "<function> ?", which never matches the Swift side.
# <crate>
contract_from_disassembly() {
    awk -v crate="$1" '
        function number(text,   digits, value, i) {
            if (substr(text, 1, 2) != "0x") return text + 0
            digits = tolower(substr(text, 3))
            value = 0
            for (i = 1; i <= length(digits); i++) {
                value = value * 16 + index("0123456789abcdef", substr(digits, i, 1)) - 1
            }
            return value
        }
        function report(value) {
            name = (name == "ffi_" crate "_uniffi_contract_version") ? "contract_version" : name
            print name, value
            state = 0
        }
        /^[0-9a-f]+ <_[A-Za-z0-9_]+>:$/ {
            if (state != 0) report("?")
            name = substr($2, 3, length($2) - 4)
            state = 1
            next
        }
        state == 1 && /[[:space:]]mov[[:space:]]+w0, #(0x[0-9a-f]+|[0-9]+)/ {
            match($0, /#(0x[0-9a-f]+|[0-9]+)/)
            value = number(substr($0, RSTART + 1, RLENGTH - 1))
            state = 2
            next
        }
        state == 2 && /[[:space:]]ret$/ { report(value); next }
        state != 0 && /^[[:space:]]+[0-9a-f]+:/ { report("?") }
        END { if (state != 0) report("?") }
    '
}

# The contract of a static library (an archive, whose members are disassembled one by one).
# <library> <work directory> <crate>
static_library_contract() {
    local library=$1 work=$2 crate=$3 symbols member
    # "<member> <symbol>" for each checksum function and the contract version function.
    symbols="$(xcrun nm -gU -A "$library" 2> /dev/null | awk -v prefix="$library:" -v crate="$crate" '
        index($0, prefix) == 1 && $(NF - 1) == "T" \
            && $NF ~ ("^_(uniffi_" crate "_checksum_[A-Za-z0-9_]+|ffi_" crate "_uniffi_contract_version)$") {
            rest = substr($0, length(prefix) + 1)
            print substr(rest, 1, index(rest, ": ") - 1), $NF
        }')"
    [ -n "$symbols" ] || return 0
    mkdir -p "$work"
    while IFS= read -r member; do
        (cd "$work" && ar -x "$library" "$member")
        (cd "$work" && xcrun llvm-objdump \
            --disassemble-symbols="$(awk -v m="$member" '$1 == m { print $2 }' <<< "$symbols" | paste -sd, -)" \
            "$member")
    done < <(cut -d' ' -f1 <<< "$symbols" | sort -u) | contract_from_disassembly "$crate"
}

# The contract of a dynamic library (a thin Mach-O binary, disassembled in one go).
# <library> <crate>
dynamic_library_contract() {
    local library=$1 crate=$2 symbols
    symbols="$(xcrun nm -gU "$library" 2> /dev/null | awk -v crate="$crate" '
        $2 == "T" && $3 ~ ("^_(uniffi_" crate "_checksum_[A-Za-z0-9_]+|ffi_" crate "_uniffi_contract_version)$") {
            print $3
        }' | paste -sd, -)"
    [ -n "$symbols" ] || return 0
    xcrun llvm-objdump --disassemble-symbols="$symbols" "$library" | contract_from_disassembly "$crate"
}

# <swift file> <crate> <kind: static or dynamic> <xcframework directory> <library>...
# Fails unless the Swift file's contract is each library's.
check_contract() {
    local swift=$1 crate=$2 kind=$3 xcframework=$4 swift_contract_text library_contract_text library slice index=0
    shift 4
    swift_contract_text="$(swift_contract "$swift" "$crate" | sort)"
    grep -q '^contract_version ' <<< "$swift_contract_text" \
        || fail "$(basename "$swift") declares no UniFFI contract version; it is not UniFFI Swift for $crate"
    grep -q "^uniffi_${crate}_checksum_" <<< "$swift_contract_text" \
        || fail "$(basename "$swift") checks no $crate API checksums; it is not UniFFI Swift for $crate"
    for library in "$@"; do
        index=$((index + 1))
        slice="$(slice_of "$library" "$xcframework")"
        if [ "$kind" = static ]; then
            library_contract_text="$(static_library_contract "$library" "$STAGING/objects-$crate-$index" "$crate" | sort)"
        else
            library_contract_text="$(dynamic_library_contract "$library" "$crate" | sort)"
        fi
        if [ "$swift_contract_text" != "$library_contract_text" ]; then
            echo "UniFFI contract of $(basename "$swift") (<) and of the $crate $slice library (>):" >&2
            diff <(echo "$swift_contract_text") <(echo "$library_contract_text") >&2 || true
            fail "$(basename "$swift") does not belong to the $crate library of this build; take both from one build"
        fi
        echo "$(basename "$swift") matches the UniFFI contract of the $crate $slice library"
    done
}

check_contract "$BUILD_DIR/$SWIFT_FILE" navia_core static "$STAGED_XCFRAMEWORK_CORE" "${LIBRARIES_CORE[@]}"
check_contract "$BUILD_DIR/$TOR_SWIFT_FILE" navia_tor dynamic "$STAGED_XCFRAMEWORK_TOR" "${LIBRARIES_TOR[@]}"
CONTRACT_VERSION="$(swift_contract "$BUILD_DIR/$SWIFT_FILE" navia_core | sed -n 's/^contract_version //p')"
TOR_CONTRACT_VERSION="$(swift_contract "$BUILD_DIR/$TOR_SWIFT_FILE" navia_tor | sed -n 's/^contract_version //p')"

# The uniffi version a library was built with, from the uniffi_core crate paths its panic
# locations carry. <library> <name>
uniffi_version_of() {
    local versions
    versions="$(grep -a -o -E 'uniffi_core-[0-9]+\.[0-9]+\.[0-9]+' "$1" | sort -u || true)"
    [ "$(grep -c . <<< "$versions")" = 1 ] \
        || fail "cannot tell the uniffi version of $2 (found: ${versions:-none})"
    echo "${versions#uniffi_core-}"
}

UNIFFI_VERSION="$(uniffi_version_of "${LIBRARIES_CORE[0]}" "$LIBRARY")"
TOR_UNIFFI_VERSION="$(uniffi_version_of "${LIBRARIES_TOR[0]}" "$TOR_LIBRARY")"

SWIFT_SHA256="$(shasum -a 256 "$BUILD_DIR/$SWIFT_FILE" | cut -d' ' -f1)"
TOR_SWIFT_SHA256="$(shasum -a 256 "$BUILD_DIR/$TOR_SWIFT_FILE" | cut -d' ' -f1)"

# 4. This build against navia.lock.
cat > "$STAGING/build" << EOF
navia_commit=$COMMIT
source=$SOURCE
xcframework_zip_checksum=$CHECKSUM
navia_core_swift_sha256=$SWIFT_SHA256
uniffi_version=$UNIFFI_VERSION
uniffi_contract_version=$CONTRACT_VERSION
tor_xcframework_zip_checksum=$TOR_CHECKSUM
navia_tor_swift_sha256=$TOR_SWIFT_SHA256
tor_uniffi_version=$TOR_UNIFFI_VERSION
tor_uniffi_contract_version=$TOR_CONTRACT_VERSION
pt_xcframework_zip_checksum=$PT_CHECKSUM
EOF

value_in() {
    sed -n "s/^$2=//p" "$1"
}

# The values that make a build the pinned one: for a release the lock names, the zips as well.
LOCK_KEYS="$PINNED_KEYS"
if [ "$MODE" = release ] && [ -f "$LOCK" ] && [ "$(value_in "$LOCK" source)" = "$SOURCE" ]; then
    LOCK_KEYS="$PINNED_KEYS $RELEASE_KEYS"
fi

KEEP_LOCK=false
if [ -f "$LOCK" ]; then
    KEEP_LOCK=true
    for key in $LOCK_KEYS; do
        if [ "$(value_in "$STAGING/build" "$key")" != "$(value_in "$LOCK" "$key")" ]; then
            KEEP_LOCK=false
        fi
    done
fi
if $LOCKED; then
    [ -f "$LOCK" ] || fail "${LOCK#"$REPO_ROOT/"} is missing; --update-lock writes it"
    [[ "$COMMIT" != *-dirty ]] \
        || fail "a locked install is a build of a navia commit, and a dirty checkout builds what no commit holds; --update-lock installs it anyway"
    if ! $KEEP_LOCK; then
        for key in $LOCK_KEYS; do
            echo "$key: this build $(value_in "$STAGING/build" "$key"), navia.lock $(value_in "$LOCK" "$key")" >&2
        done
        fail "this build is not a build of what navia.lock pins; --update-lock installs it and writes the lock"
    fi
fi

# 5. Install.
{
    echo "// swift-format-ignore-file"
    cat "$BUILD_DIR/$SWIFT_FILE"
} > "$STAGING/$SWIFT_FILE"
{
    echo "// swift-format-ignore-file"
    cat "$BUILD_DIR/$TOR_SWIFT_FILE"
} > "$STAGING/$TOR_SWIFT_FILE"
{
    echo "# The Navia build scripts/navia/fetch.sh installed in this checkout (not committed)."
    echo "# NaviaInstallTests checks the installed files against it, and it against navia.lock."
    cat "$STAGING/build"
    for library in "${LIBRARIES_CORE[@]}"; do
        echo "libnavia_core_sha256.$(slice_of "$library" "$STAGED_XCFRAMEWORK_CORE")=$(shasum -a 256 "$library" | cut -d' ' -f1)"
    done
    for library in "${LIBRARIES_TOR[@]}"; do
        echo "navia_torFFI_sha256.$(slice_of "$library" "$STAGED_XCFRAMEWORK_TOR")=$(shasum -a 256 "$library" | cut -d' ' -f1)"
    done
    for library in "${LIBRARIES_PT[@]}"; do
        echo "NaviaPT_sha256.$(slice_of "$library" "$STAGED_XCFRAMEWORK_PT")=$(shasum -a 256 "$library" | cut -d' ' -f1)"
    done
} > "$STAGING/navia.installed"
{
    echo "# The Navia build pinned by scripts/navia/fetch.sh, which writes this file."
    echo "# navia_core_swift_sha256 and navia_tor_swift_sha256 are the build's navia_core.swift and"
    echo "# navia_tor.swift, before the script adds its swift-format-ignore-file line. The zip"
    echo "# checksums are the zips of the build named by source; a rebuild of navia_commit has the same"
    echo "# Swift files and other checksums."
    cat "$STAGING/build"
    echo "date=$(date -u +%Y-%m-%d)"
} > "$STAGING/navia.lock"

rm -f "$INSTALLED"
rm -rf "${VENDOR_DIR:?}/$XCFRAMEWORK" "${VENDOR_DIR:?}/$TOR_XCFRAMEWORK" "${VENDOR_DIR:?}/$PT_XCFRAMEWORK"
mv "$STAGED_XCFRAMEWORK_CORE" "$VENDOR_DIR/$XCFRAMEWORK"
mv "$STAGED_XCFRAMEWORK_TOR" "$VENDOR_DIR/$TOR_XCFRAMEWORK"
mv "$STAGED_XCFRAMEWORK_PT" "$VENDOR_DIR/$PT_XCFRAMEWORK"
mkdir -p "$BINDINGS_DIR" "$TOR_BINDINGS_DIR"
mv "$STAGING/$SWIFT_FILE" "$BINDINGS_DIR/$SWIFT_FILE"
mv "$STAGING/$TOR_SWIFT_FILE" "$TOR_BINDINGS_DIR/$TOR_SWIFT_FILE"
mv "$STAGING/navia.installed" "$INSTALLED"
if ! $KEEP_LOCK; then
    mv "$STAGING/navia.lock" "$LOCK"
fi

echo "Installed Navia $COMMIT ($SOURCE), uniffi $UNIFFI_VERSION (core) and $TOR_UNIFFI_VERSION (tor):"
echo "  ${VENDOR_DIR#"$REPO_ROOT/"}/$XCFRAMEWORK (checksum $CHECKSUM)"
echo "  ${BINDINGS_DIR#"$REPO_ROOT/"}/$SWIFT_FILE"
echo "  ${VENDOR_DIR#"$REPO_ROOT/"}/$TOR_XCFRAMEWORK (checksum $TOR_CHECKSUM)"
echo "  ${TOR_BINDINGS_DIR#"$REPO_ROOT/"}/$TOR_SWIFT_FILE"
echo "  ${VENDOR_DIR#"$REPO_ROOT/"}/$PT_XCFRAMEWORK (checksum $PT_CHECKSUM)"
echo "  ${INSTALLED#"$REPO_ROOT/"}"
if $KEEP_LOCK; then
    echo "  ${LOCK#"$REPO_ROOT/"} pins this build and is unchanged"
else
    echo "  ${LOCK#"$REPO_ROOT/"}"
fi
