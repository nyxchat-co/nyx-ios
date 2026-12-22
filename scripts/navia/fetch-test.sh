#!/bin/bash

# Tests scripts/navia/fetch.sh in a scratch copy of this repository's layout, with the Navia build
# installed here as its input (the core library, navia-tor and go-pt). Each refusal has to exit 1
# and leave the copy's Vendor/Navia, Swift bindings and navia.lock byte for byte as they were; each
# accepted build has to install the build and pin what it should.
#
# Usage: scripts/navia/fetch-test.sh
#
# Needs a Navia build installed by scripts/navia/fetch.sh. The test zips it back into navia build
# directories in a scratch navia checkout, and runs the real contract check on its libraries.
# cargo audit, gh and navia's build scripts are stubs, so the test needs neither the network nor
# cargo-audit, and changes nothing in this repository.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
INSTALLED_XCFRAMEWORK="$REPO_ROOT/Vendor/Navia/navia_coreFFI.xcframework"
INSTALLED_SWIFT="$REPO_ROOT/Packages/NaviaBindings/Sources/Navia/navia_core.swift"
INSTALLED_TOR_XCFRAMEWORK="$REPO_ROOT/Vendor/Navia/navia_torFFI.xcframework"
INSTALLED_TOR_SWIFT="$REPO_ROOT/Packages/NaviaBindings/Sources/NaviaTor/navia_tor.swift"
INSTALLED_PT_XCFRAMEWORK="$REPO_ROOT/Vendor/Navia/NaviaPT.xcframework"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

[ -d "$INSTALLED_XCFRAMEWORK" ] && [ -f "$INSTALLED_SWIFT" ] \
    && [ -d "$INSTALLED_TOR_XCFRAMEWORK" ] && [ -f "$INSTALLED_TOR_SWIFT" ] \
    && [ -d "$INSTALLED_PT_XCFRAMEWORK" ] \
    || fail "no Navia build is installed; run scripts/navia/fetch.sh first"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export FETCH_TEST_WORK="$WORK"

REPO="$WORK/repo"   # the repository fetch.sh installs into
NAVIA="$WORK/navia" # the navia checkout
BUILD="$NAVIA/ios/build"
PT_BUILD="$NAVIA/go-pt/build/ios"
STUBS="$WORK/bin"
LOCK="$REPO/Vendor/Navia/navia.lock"
INSTALLED="$REPO/Vendor/Navia/navia.installed"

mkdir -p "$REPO/scripts/navia" "$STUBS" "$NAVIA/scripts" "$NAVIA/rust/.cargo" \
    "$NAVIA/ios/Navia/Generated" "$NAVIA/ios/NaviaTor/Generated" "$BUILD" "$PT_BUILD"
cp "$SCRIPT_DIR/fetch.sh" "$REPO/scripts/navia/fetch.sh"

# cargo audit: keeps the Cargo.lock and audit.toml it audits in $FETCH_TEST_WORK/audited, and
# exits with $FETCH_TEST_AUDIT_EXIT.
cat > "$STUBS/cargo" << 'EOF'
#!/bin/bash
[ "${1:-}" = audit ] || { echo "cargo stub: only cargo audit" >&2; exit 1; }
[ "${2:-}" = --version ] && { echo "cargo-audit-audit stub"; exit 0; }
rm -rf "$FETCH_TEST_WORK/audited"
mkdir -p "$FETCH_TEST_WORK/audited"
cp Cargo.lock "$FETCH_TEST_WORK/audited/"
if [ -f .cargo/audit.toml ]; then cp .cargo/audit.toml "$FETCH_TEST_WORK/audited/"; fi
exit "${FETCH_TEST_AUDIT_EXIT:-0}"
EOF

# gh run view prints $FETCH_TEST_RUN, the run's fields as fetch.sh asks for them; gh run download
# copies $FETCH_TEST_ARTIFACT into its -D directory. --release uses no gh: it runs the real curl
# on a file:// release and the real git ls-remote on a local repository.
cat > "$STUBS/gh" << 'EOF'
#!/bin/bash
case "$1 $2" in
    "run view")
        echo "$FETCH_TEST_RUN"
        ;;
    "run download")
        while [ $# -gt 0 ]; do
            if [ "$1" = -D ]; then directory=$2; fi
            shift
        done
        mkdir -p "$directory" && cp -R "$FETCH_TEST_ARTIFACT/." "$directory/"
        ;;
    *)
        echo "gh stub: unexpected gh $*" >&2
        exit 1
        ;;
esac
EOF
chmod +x "$STUBS/cargo" "$STUBS/gh"

# The navia checkout: the build's bindings in ios/Navia/Generated and ios/NaviaTor/Generated, a Rust
# lockfile and its audit ignore list, and build scripts that leave ios/build and go-pt/build/ios as
# the test prepares them.
tail -n +2 "$INSTALLED_SWIFT" > "$WORK/navia_core.swift"
tail -n +2 "$INSTALLED_TOR_SWIFT" > "$WORK/navia_tor.swift"
cp "$WORK/navia_core.swift" "$NAVIA/ios/Navia/Generated/"
cp "$WORK/navia_tor.swift" "$NAVIA/ios/NaviaTor/Generated/"
printf 'version = 4\n' > "$NAVIA/rust/Cargo.lock"
printf '[advisories]\nignore = []\n' > "$NAVIA/rust/.cargo/audit.toml"
for script in build-xcframework.sh build-tor-xcframework.sh build-pt-ios.sh; do
    printf '#!/bin/bash\n# Stub: the build directories hold the build already.\n' > "$NAVIA/scripts/$script"
done
printf '/ios/build*/\n/go-pt/build/\n' > "$NAVIA/.gitignore"
git -C "$NAVIA" init -q

commit_navia() {
    git -C "$NAVIA" add -A
    git -C "$NAVIA" -c user.name=fetch-test -c user.email=fetch-test@localhost \
        -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m "$1"
    git -C "$NAVIA" rev-parse HEAD
}
COMMIT="$(commit_navia "A navia build")"

# A clone of a file or directory where the volume allows it, a copy otherwise.
copy() {
    cp -cR "$1" "$2" 2> /dev/null || {
        rm -rf "$2"
        cp -R "$1" "$2"
    }
}

# <xcframework> zipped into <dir> as navia's build scripts zip it, with its SwiftPM checksum.
make_zip() {
    local name
    name="$(basename "$1")"
    ditto -c -k --sequesterRsrc --keepParent "$1" "$2/$name.zip"
    swift package compute-checksum "$2/$name.zip" > "$2/$name.zip.checksum"
}

make_zip "$INSTALLED_XCFRAMEWORK" "$BUILD"
make_zip "$INSTALLED_TOR_XCFRAMEWORK" "$BUILD"
make_zip "$INSTALLED_PT_XCFRAMEWORK" "$PT_BUILD"
# fetch.sh --local zips NaviaPT again, so the cases after it put this zip back. --prebuilt zips
# the NaviaPT.xcframework next to it and reads no zip from that directory.
PT_ORIGINAL="$WORK/pt-original"
mkdir -p "$PT_ORIGINAL"
cp "$PT_BUILD/NaviaPT.xcframework.zip" "$PT_BUILD/NaviaPT.xcframework.zip.checksum" "$PT_ORIGINAL/"
cp "$WORK/navia_core.swift" "$WORK/navia_tor.swift" "$BUILD/"
# What scripts/build-pt-ios.sh leaves next to its zip; fetch.sh --local zips it again.
copy "$INSTALLED_PT_XCFRAMEWORK" "$PT_BUILD/NaviaPT.xcframework"
CHECKSUM="$(cat "$BUILD/navia_coreFFI.xcframework.zip.checksum")"
TOR_CHECKSUM="$(cat "$BUILD/navia_torFFI.xcframework.zip.checksum")"
PT_CHECKSUM="$(cat "$PT_BUILD/NaviaPT.xcframework.zip.checksum")"
SWIFT_SHA256="$(shasum -a 256 "$WORK/navia_core.swift" | cut -d' ' -f1)"
TOR_SWIFT_SHA256="$(shasum -a 256 "$WORK/navia_tor.swift" | cut -d' ' -f1)"
CONTRACT_VERSION="$(sed -n -E 's/^[[:space:]]*let bindings_contract_version = ([0-9]+)$/\1/p' \
    "$WORK/navia_core.swift")"
TOR_CONTRACT_VERSION="$(sed -n -E 's/^[[:space:]]*let bindings_contract_version = ([0-9]+)$/\1/p' \
    "$WORK/navia_tor.swift")"

CASE=""
FETCH_TEST_TAG_REMOTE="$WORK/no-remote"

# A build installs only if navia.lock pins it, which is the default. The cases of the other
# builds pass --update-lock, unless FETCH_TEST_DEFAULT_LOCK is set or the case passes --locked.
run_fetch() {
    local args=("$@")
    if [ -z "${FETCH_TEST_DEFAULT_LOCK:-}" ] && [[ " $* " != *" --locked "* ]]; then
        args=(--update-lock "$@")
    fi
    set -- "${args[@]}"
    set +e
    PATH="$STUBS:$PATH" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$FETCH_TEST_TAG_REMOTE.insteadOf" \
        GIT_CONFIG_VALUE_0="https://github.com/nyxchat-co/navia.git" \
        NAVIA_RELEASE_BASE="file://$WORK/releases" bash "$REPO/scripts/navia/fetch.sh" "$@" > "$WORK/output" 2>&1
    STATUS=$?
    set -e
}

# Every path under the scratch repository's Vendor and Packages, each file with its SHA-256.
state() {
    (cd "$REPO" && find Vendor Packages -print 2> /dev/null | LC_ALL=C sort | while IFS= read -r path; do
        if [ -f "$path" ]; then
            echo "$path $(shasum -a 256 < "$path" | cut -d' ' -f1)"
        else
            echo "$path"
        fi
    done)
}

# <message> <fetch.sh arguments...>: fetch.sh exits 1, says <message>, and changes nothing.
expect_refusal() {
    local message=$1 before
    shift
    before="$(state)"
    run_fetch "$@"
    if [ "$STATUS" != 1 ]; then
        cat "$WORK/output" >&2
        fail "$CASE: fetch.sh exited $STATUS, expected 1"
    fi
    if ! grep -q -F -- "$message" "$WORK/output"; then
        cat "$WORK/output" >&2
        fail "$CASE: fetch.sh did not say \"$message\""
    fi
    [ "$(state)" = "$before" ] || fail "$CASE: the refusal changed Vendor/Navia, the Swift bindings or navia.lock"
    echo "ok - $CASE"
}

# <fetch.sh arguments...>: fetch.sh exits 0.
expect_install() {
    run_fetch "$@"
    if [ "$STATUS" != 0 ]; then
        cat "$WORK/output" >&2
        fail "$CASE: fetch.sh exited $STATUS, expected 0"
    fi
}

# <what> <actual> <expected>
expect_equal() {
    [ "$2" = "$3" ] || fail "$CASE: $1 is \"$2\", expected \"$3\""
}

value_in() {
    sed -n "s/^$2=//p" "$1"
}

CASE="--prebuilt installs a build, pins it and records the installed slices"
expect_install --prebuilt "$BUILD" --commit "${COMMIT:0:7}"
expect_equal "navia_commit" "$(value_in "$LOCK" navia_commit)" "$COMMIT"
expect_equal "source" "$(value_in "$LOCK" source)" prebuilt
expect_equal "xcframework_zip_checksum" "$(value_in "$LOCK" xcframework_zip_checksum)" "$CHECKSUM"
expect_equal "navia_core_swift_sha256" "$(value_in "$LOCK" navia_core_swift_sha256)" "$SWIFT_SHA256"
expect_equal "uniffi_contract_version" "$(value_in "$LOCK" uniffi_contract_version)" "$CONTRACT_VERSION"
[ -n "$(value_in "$LOCK" uniffi_version)" ] || fail "$CASE: navia.lock has no uniffi_version"
expect_equal "tor_xcframework_zip_checksum" "$(value_in "$LOCK" tor_xcframework_zip_checksum)" "$TOR_CHECKSUM"
expect_equal "navia_tor_swift_sha256" "$(value_in "$LOCK" navia_tor_swift_sha256)" "$TOR_SWIFT_SHA256"
expect_equal "tor_uniffi_contract_version" "$(value_in "$LOCK" tor_uniffi_contract_version)" "$TOR_CONTRACT_VERSION"
[ -n "$(value_in "$LOCK" tor_uniffi_version)" ] || fail "$CASE: navia.lock has no tor_uniffi_version"
# --prebuilt zips NaviaPT itself, so its zip is not the one made above, only a zip of the same files.
[[ "$(value_in "$LOCK" pt_xcframework_zip_checksum)" =~ ^[0-9a-f]{64}$ ]] \
    || fail "$CASE: navia.lock has no pt_xcframework_zip_checksum"
for key in navia_commit source xcframework_zip_checksum navia_core_swift_sha256 uniffi_version \
    uniffi_contract_version tor_xcframework_zip_checksum navia_tor_swift_sha256 tor_uniffi_version \
    tor_uniffi_contract_version pt_xcframework_zip_checksum; do
    expect_equal "$key in navia.installed" "$(value_in "$INSTALLED" "$key")" "$(value_in "$LOCK" "$key")"
done
for xcframework in navia_coreFFI navia_torFFI NaviaPT; do
    diff -r "$REPO_ROOT/Vendor/Navia/$xcframework.xcframework" "$REPO/Vendor/Navia/$xcframework.xcframework" > /dev/null \
        || fail "$CASE: the installed $xcframework.xcframework is not the zipped one"
done
cmp -s <(echo "// swift-format-ignore-file" && cat "$WORK/navia_core.swift") \
    "$REPO/Packages/NaviaBindings/Sources/Navia/navia_core.swift" \
    || fail "$CASE: the installed navia_core.swift is not the build's with the swift-format-ignore-file line"
cmp -s <(echo "// swift-format-ignore-file" && cat "$WORK/navia_tor.swift") \
    "$REPO/Packages/NaviaBindings/Sources/NaviaTor/navia_tor.swift" \
    || fail "$CASE: the installed navia_tor.swift is not the build's with the swift-format-ignore-file line"
# <xcframework> <library in a slice> <navia.installed key prefix>: the slices installed and recorded.
expect_slices() {
    local slices=0 library slice
    for library in "$REPO/Vendor/Navia/$1"/*/"$2"; do
        slices=$((slices + 1))
        slice="${library#"$REPO/Vendor/Navia/$1/"}"
        slice="${slice%%/*}"
        expect_equal "$3$slice" "$(value_in "$INSTALLED" "$3$slice")" \
            "$(shasum -a 256 "$library" | cut -d' ' -f1)"
    done
    expect_equal "the $3 slices in navia.installed" \
        "$(awk -v prefix="$3" 'index($0, prefix) == 1 { count++ } END { print count + 0 }' "$INSTALLED")" "$slices"
}
expect_slices navia_coreFFI.xcframework libnavia_core.a libnavia_core_sha256.
expect_slices navia_torFFI.xcframework navia_torFFI.framework/navia_torFFI navia_torFFI_sha256.
expect_slices NaviaPT.xcframework NaviaPT.framework/NaviaPT NaviaPT_sha256.
cmp -s "$WORK/audited/Cargo.lock" "$NAVIA/rust/Cargo.lock" \
    || fail "$CASE: cargo audit did not audit the commit's rust/Cargo.lock"
cmp -s "$WORK/audited/audit.toml" "$NAVIA/rust/.cargo/audit.toml" \
    || fail "$CASE: cargo audit did not run under the commit's rust/.cargo/audit.toml"
echo "ok - $CASE"

CASE="a rezipped build of the pinned commit leaves navia.lock as it is, with and without --locked"
LOCK_BEFORE="$(cat "$LOCK")"
REZIPPED="$NAVIA/ios/build-rezipped"
REZIPPED_PT="$WORK/rezipped-pt"
mkdir -p "$WORK/rezipped" "$REZIPPED" "$REZIPPED_PT"
for xcframework in "$INSTALLED_XCFRAMEWORK" "$INSTALLED_TOR_XCFRAMEWORK" "$INSTALLED_PT_XCFRAMEWORK"; do
    cp -R "$xcframework" "$WORK/rezipped/"
    touch -t 202001010000 "$WORK/rezipped/$(basename "$xcframework")/Info.plist"
done
make_zip "$WORK/rezipped/navia_coreFFI.xcframework" "$REZIPPED"
make_zip "$WORK/rezipped/navia_torFFI.xcframework" "$REZIPPED"
make_zip "$WORK/rezipped/NaviaPT.xcframework" "$REZIPPED_PT"
cp "$WORK/navia_core.swift" "$WORK/navia_tor.swift" "$REZIPPED/"
REZIPPED_CHECKSUM="$(cat "$REZIPPED/navia_coreFFI.xcframework.zip.checksum")"
REZIPPED_TOR_CHECKSUM="$(cat "$REZIPPED/navia_torFFI.xcframework.zip.checksum")"
REZIPPED_PT_CHECKSUM="$(cat "$REZIPPED_PT/NaviaPT.xcframework.zip.checksum")"
[ "$REZIPPED_CHECKSUM" != "$CHECKSUM" ] || fail "$CASE: the rezipped core has the first zip's checksum"
[ "$REZIPPED_TOR_CHECKSUM" != "$TOR_CHECKSUM" ] || fail "$CASE: the rezipped navia-tor has the first zip's checksum"
[ "$REZIPPED_PT_CHECKSUM" != "$PT_CHECKSUM" ] || fail "$CASE: the rezipped NaviaPT has the first zip's checksum"
# fetch.sh --prebuilt zips the NaviaPT.xcframework in the checkout's go-pt/build/ios.
rm -rf "$PT_BUILD/NaviaPT.xcframework"
copy "$WORK/rezipped/NaviaPT.xcframework" "$PT_BUILD/NaviaPT.xcframework"
expect_install --prebuilt "$REZIPPED" --commit "$COMMIT"
expect_equal "navia.lock" "$(cat "$LOCK")" "$LOCK_BEFORE"
expect_equal "xcframework_zip_checksum in navia.installed" \
    "$(value_in "$INSTALLED" xcframework_zip_checksum)" "$REZIPPED_CHECKSUM"
expect_equal "tor_xcframework_zip_checksum in navia.installed" \
    "$(value_in "$INSTALLED" tor_xcframework_zip_checksum)" "$REZIPPED_TOR_CHECKSUM"
[ "$(value_in "$INSTALLED" pt_xcframework_zip_checksum)" != "$PT_CHECKSUM" ] \
    || fail "$CASE: navia.installed has the first NaviaPT zip's checksum"
rm -rf "$PT_BUILD/NaviaPT.xcframework"
copy "$INSTALLED_PT_XCFRAMEWORK" "$PT_BUILD/NaviaPT.xcframework"
expect_install --prebuilt "$BUILD" --commit "$COMMIT" --locked
expect_equal "navia.lock" "$(cat "$LOCK")" "$LOCK_BEFORE"
expect_equal "xcframework_zip_checksum in navia.installed" \
    "$(value_in "$INSTALLED" xcframework_zip_checksum)" "$CHECKSUM"
expect_equal "tor_xcframework_zip_checksum in navia.installed" \
    "$(value_in "$INSTALLED" tor_xcframework_zip_checksum)" "$TOR_CHECKSUM"
echo "ok - $CASE"

CASE="--prebuilt zips the checkout's NaviaPT.xcframework and ignores a NaviaPT zip left next to it"
# A zip of another NaviaPT build, with its own checksum file, as an earlier fetch.sh --local leaves.
mkdir -p "$WORK/stale-pt"
cp -R "$INSTALLED_PT_XCFRAMEWORK" "$WORK/stale-pt/"
echo "another build" > "$WORK/stale-pt/NaviaPT.xcframework/stale-marker"
make_zip "$WORK/stale-pt/NaviaPT.xcframework" "$PT_BUILD"
STALE_PT_CHECKSUM="$(cat "$PT_BUILD/NaviaPT.xcframework.zip.checksum")"
expect_install --prebuilt "$BUILD" --commit "$COMMIT" --locked
[ ! -e "$REPO/Vendor/Navia/NaviaPT.xcframework/stale-marker" ] \
    || fail "$CASE: the installed NaviaPT.xcframework is the stale zip's"
diff -r "$PT_BUILD/NaviaPT.xcframework" "$REPO/Vendor/Navia/NaviaPT.xcframework" > /dev/null \
    || fail "$CASE: the installed NaviaPT.xcframework is not the checkout's"
[ "$(value_in "$INSTALLED" pt_xcframework_zip_checksum)" != "$STALE_PT_CHECKSUM" ] \
    || fail "$CASE: navia.installed has the stale zip's checksum"
cp "$PT_ORIGINAL/NaviaPT.xcframework.zip" "$PT_ORIGINAL/NaviaPT.xcframework.zip.checksum" "$PT_BUILD/"
echo "ok - $CASE"

CASE="--prebuilt gives the NaviaPT frameworks the app's minimum OS version and a reverse-DNS identifier"
# A NaviaPT as gomobile writes it: MinimumOSVersion 100.0 and the bundle identifier NaviaPT.
rm -rf "$PT_BUILD/NaviaPT.xcframework"
copy "$INSTALLED_PT_XCFRAMEWORK" "$PT_BUILD/NaviaPT.xcframework"
for plist in "$PT_BUILD"/NaviaPT.xcframework/*/NaviaPT.framework/Info.plist; do
    /usr/libexec/PlistBuddy -c "Set :MinimumOSVersion 100.0" -c "Set :CFBundleIdentifier NaviaPT" "$plist"
done
expect_install --prebuilt "$BUILD" --commit "$COMMIT" --locked
plists=0
for plist in "$REPO"/Vendor/Navia/NaviaPT.xcframework/*/NaviaPT.framework/Info.plist; do
    plists=$((plists + 1))
    expect_equal "MinimumOSVersion of $plist" \
        "$(/usr/libexec/PlistBuddy -c "Print :MinimumOSVersion" "$plist")" 17.0
    expect_equal "CFBundleIdentifier of $plist" \
        "$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$plist")" com.nyx.navia.pt
done
[ "$plists" -gt 0 ] || fail "$CASE: the install has no NaviaPT.framework/Info.plist"
for library in "$PT_BUILD"/NaviaPT.xcframework/*/NaviaPT.framework/NaviaPT; do
    cmp -s "$library" "$REPO/Vendor/Navia/NaviaPT.xcframework/${library#"$PT_BUILD/NaviaPT.xcframework/"}" \
        || fail "$CASE: the install changed the library $library"
done
rm -rf "$PT_BUILD/NaviaPT.xcframework"
copy "$INSTALLED_PT_XCFRAMEWORK" "$PT_BUILD/NaviaPT.xcframework"
echo "ok - $CASE"

CASE="--local installs the checkout's build at its HEAD, and audits its rust/Cargo.lock"
expect_install --local "$NAVIA" --locked
expect_equal "navia.lock" "$(cat "$LOCK")" "$LOCK_BEFORE"
expect_equal "navia_commit in navia.installed" "$(value_in "$INSTALLED" navia_commit)" "$COMMIT"
expect_equal "source in navia.installed" "$(value_in "$INSTALLED" source)" local
cmp -s "$WORK/audited/Cargo.lock" "$NAVIA/rust/Cargo.lock" \
    || fail "$CASE: cargo audit did not audit the checkout's rust/Cargo.lock"
# NaviaPT is zipped from the checkout's go-pt/build/ios/NaviaPT.xcframework, as navia's PR
# validation zips it.
expect_equal "pt_xcframework_zip_checksum in navia.installed" \
    "$(value_in "$INSTALLED" pt_xcframework_zip_checksum)" \
    "$(swift package compute-checksum "$PT_BUILD/NaviaPT.xcframework.zip")"
echo "ok - $CASE"

CASE="--local --locked refuses the build of a dirty checkout"
touch "$NAVIA/uncommitted"
expect_refusal "a dirty checkout builds what no commit holds" --local "$NAVIA" --locked
rm "$NAVIA/uncommitted"
# Both --local runs zipped NaviaPT again.
cp "$PT_ORIGINAL/NaviaPT.xcframework.zip" "$PT_ORIGINAL/NaviaPT.xcframework.zip.checksum" "$PT_BUILD/"

cp "$LOCK" "$WORK/navia.lock"
for key in navia_core_swift_sha256 navia_tor_swift_sha256 tor_uniffi_contract_version; do
    CASE="--locked refuses a build of other than navia.lock pins: $key"
    sed "s/^$key=.*/$key=$(printf '%064d' 0)/" "$WORK/navia.lock" > "$LOCK"
    expect_refusal "this build is not a build of what navia.lock pins" --prebuilt "$BUILD" --commit "$COMMIT" --locked
done
cp "$WORK/navia.lock" "$LOCK"

for xcframework in navia_coreFFI navia_torFFI; do
    CASE="a $xcframework zip that does not match its checksum file is refused"
    BAD_CHECKSUM="$NAVIA/ios/build-bad-checksum-$xcframework"
    copy "$BUILD" "$BAD_CHECKSUM"
    printf '%064d\n' 0 > "$BAD_CHECKSUM/$xcframework.xcframework.zip.checksum"
    expect_refusal "but $xcframework.xcframework.zip.checksum says" --prebuilt "$BAD_CHECKSUM" --commit "$COMMIT"
done

for file in navia_coreFFI.xcframework.zip navia_core.swift navia_torFFI.xcframework.zip \
    navia_torFFI.xcframework.zip.checksum navia_tor.swift; do
    CASE="a build without $file is refused"
    MISSING="$NAVIA/ios/build-without-$file"
    copy "$BUILD" "$MISSING"
    rm "$MISSING/$file"
    expect_refusal "has no $file" --prebuilt "$MISSING" --commit "$COMMIT"
done

# A NaviaPT zip next to no NaviaPT.xcframework is not a build of it.
CASE="--prebuilt without the checkout's NaviaPT.xcframework is refused"
mv "$PT_BUILD/NaviaPT.xcframework" "$WORK/NaviaPT.xcframework"
expect_refusal "has no NaviaPT.xcframework" --prebuilt "$BUILD" --commit "$COMMIT"
mv "$WORK/NaviaPT.xcframework" "$PT_BUILD/NaviaPT.xcframework"

CASE="navia_core.swift with an API checksum the library does not return is refused"
UNPACK="uniffi_navia_core_checksum_method_didcominterface_unpack"
UNPACK_CHECKSUM="$(sed -n -E "s/^.*$UNPACK\(\) != ([0-9]+)\).*$/\1/p" "$WORK/navia_core.swift")"
[ -n "$UNPACK_CHECKSUM" ] || fail "$CASE: navia_core.swift does not check $UNPACK"
sed -E "s/($UNPACK\(\) != )[0-9]+/\1$((UNPACK_CHECKSUM + 1))/" "$WORK/navia_core.swift" > "$WORK/edited.swift"
! cmp -s "$WORK/edited.swift" "$WORK/navia_core.swift" || fail "$CASE: the edit changed nothing"
cp "$WORK/edited.swift" "$NAVIA/ios/Navia/Generated/navia_core.swift"
EDITED_COMMIT="$(commit_navia "Bindings from another build")"
EDITED="$NAVIA/ios/build-edited"
copy "$BUILD" "$EDITED"
cp "$WORK/edited.swift" "$EDITED/navia_core.swift"
expect_refusal "navia_core.swift does not belong to the navia_core library" --prebuilt "$EDITED" --commit "$EDITED_COMMIT"

CASE="--prebuilt refuses a navia_core.swift other than the commit's ios/Navia/Generated one"
expect_refusal "is not the ios/Navia/Generated/navia_core.swift of navia commit $COMMIT" \
    --prebuilt "$EDITED" --commit "$COMMIT"

CASE="navia_tor.swift with an API checksum the library does not return is refused"
TOR_CHECK="uniffi_navia_tor_checksum_func_pow_verify"
TOR_CHECK_VALUE="$(sed -n -E "s/^.*$TOR_CHECK\(\) != ([0-9]+)\).*$/\1/p" "$WORK/navia_tor.swift")"
[ -n "$TOR_CHECK_VALUE" ] || fail "$CASE: navia_tor.swift does not check $TOR_CHECK"
sed -E "s/($TOR_CHECK\(\) != )[0-9]+/\1$((TOR_CHECK_VALUE + 1))/" "$WORK/navia_tor.swift" > "$WORK/edited_tor.swift"
! cmp -s "$WORK/edited_tor.swift" "$WORK/navia_tor.swift" || fail "$CASE: the edit changed nothing"
cp "$WORK/navia_core.swift" "$NAVIA/ios/Navia/Generated/navia_core.swift"
cp "$WORK/edited_tor.swift" "$NAVIA/ios/NaviaTor/Generated/navia_tor.swift"
TOR_EDITED_COMMIT="$(commit_navia "Navia-tor bindings from another build")"
TOR_EDITED="$NAVIA/ios/build-tor-edited"
copy "$BUILD" "$TOR_EDITED"
cp "$WORK/edited_tor.swift" "$TOR_EDITED/navia_tor.swift"
expect_refusal "navia_tor.swift does not belong to the navia_tor library" \
    --prebuilt "$TOR_EDITED" --commit "$TOR_EDITED_COMMIT"

CASE="--prebuilt refuses a navia_tor.swift other than the commit's ios/NaviaTor/Generated one"
expect_refusal "is not the ios/NaviaTor/Generated/navia_tor.swift of navia commit $COMMIT" \
    --prebuilt "$TOR_EDITED" --commit "$COMMIT"

CASE="--prebuilt refuses a directory outside a navia checkout that has the commit"
mkdir -p "$WORK/loose"
cp "$BUILD/navia_coreFFI.xcframework.zip.checksum" "$BUILD/navia_core.swift" "$WORK/loose/"
copy "$BUILD/navia_coreFFI.xcframework.zip" "$WORK/loose/"
expect_refusal "is not in a navia checkout that has commit" --prebuilt "$WORK/loose" --commit "$COMMIT"

CASE="--prebuilt refuses a commit whose Rust dependencies have advisories"
FETCH_TEST_AUDIT_EXIT=1 expect_refusal "have advisories" --prebuilt "$BUILD" --commit "$COMMIT"

# --artifact, for run 4242, whose head commit is HEAD_SHA and whose job built BUILT_SHA. The
# artifact keeps the directories of its files, ios/build and go-pt/build/ios.
HEAD_SHA="$(printf 'a%.0s' {1..40})"
BUILT_SHA="$(printf 'b%.0s' {1..40})"
export FETCH_TEST_ARTIFACT="$WORK/artifact"
mkdir -p "$FETCH_TEST_ARTIFACT/ios/build" "$FETCH_TEST_ARTIFACT/go-pt/build/ios"
cp "$BUILD/navia_coreFFI.xcframework.zip.checksum" "$BUILD/navia_core.swift" \
    "$BUILD/navia_torFFI.xcframework.zip.checksum" "$BUILD/navia_tor.swift" \
    "$FETCH_TEST_ARTIFACT/ios/build/"
copy "$BUILD/navia_coreFFI.xcframework.zip" "$FETCH_TEST_ARTIFACT/ios/build/"
copy "$BUILD/navia_torFFI.xcframework.zip" "$FETCH_TEST_ARTIFACT/ios/build/"
cp "$PT_BUILD/NaviaPT.xcframework.zip.checksum" "$FETCH_TEST_ARTIFACT/go-pt/build/ios/"
copy "$PT_BUILD/NaviaPT.xcframework.zip" "$FETCH_TEST_ARTIFACT/go-pt/build/ios/"

CASE="--artifact refuses a run that did not succeed"
FETCH_TEST_RUN="completed|failure|pull_request|feature|$HEAD_SHA|PR Validation" \
    expect_refusal "take a run that succeeded" --artifact 4242

CASE="--artifact refuses a run that is neither PR Validation nor a push run on main"
FETCH_TEST_RUN="completed|success|push|feature|$HEAD_SHA|PR Validation" \
    expect_refusal "take a PR Validation run or a push run on main" --artifact 4242

CASE="--artifact refuses a PR Validation artifact that does not name the commit it built"
FETCH_TEST_RUN="completed|success|pull_request|feature|$HEAD_SHA|PR Validation" \
    expect_refusal "has no navia_commit file" --artifact 4242

CASE="--artifact refuses an artifact without the navia-tor bindings"
echo "$BUILT_SHA" > "$FETCH_TEST_ARTIFACT/navia_commit"
mv "$FETCH_TEST_ARTIFACT/ios/build/navia_tor.swift" "$WORK/navia_tor.artifact.swift"
FETCH_TEST_RUN="completed|success|pull_request|feature|$HEAD_SHA|PR Validation" \
    expect_refusal "holds 0 files named navia_tor.swift" --artifact 4242
mv "$WORK/navia_tor.artifact.swift" "$FETCH_TEST_ARTIFACT/ios/build/navia_tor.swift"

CASE="--artifact refuses an artifact without the NaviaPT zip"
mv "$FETCH_TEST_ARTIFACT/go-pt/build/ios/NaviaPT.xcframework.zip" "$WORK/NaviaPT.artifact.zip"
FETCH_TEST_RUN="completed|success|pull_request|feature|$HEAD_SHA|PR Validation" \
    expect_refusal "holds 0 files named NaviaPT.xcframework.zip" --artifact 4242
mv "$WORK/NaviaPT.artifact.zip" "$FETCH_TEST_ARTIFACT/go-pt/build/ios/NaviaPT.xcframework.zip"

CASE="--artifact pins the commit the artifact names, not the run's head commit"
FETCH_TEST_RUN="completed|success|pull_request|feature|$HEAD_SHA|PR Validation" \
    expect_install --artifact 4242
expect_equal "navia_commit" "$(value_in "$LOCK" navia_commit)" "$BUILT_SHA"
expect_equal "source" "$(value_in "$LOCK" source)" "artifact:4242"
expect_equal "navia_commit in navia.installed" "$(value_in "$INSTALLED" navia_commit)" "$BUILT_SHA"
expect_equal "tor_xcframework_zip_checksum" "$(value_in "$LOCK" tor_xcframework_zip_checksum)" "$TOR_CHECKSUM"
expect_equal "pt_xcframework_zip_checksum" "$(value_in "$LOCK" pt_xcframework_zip_checksum)" "$PT_CHECKSUM"
echo "ok - $CASE"

CASE="--artifact pins the head commit of a push run on main whose artifact names none"
rm "$FETCH_TEST_ARTIFACT/navia_commit"
FETCH_TEST_RUN="completed|success|push|main|$HEAD_SHA|Main" expect_install --artifact 4242
expect_equal "navia_commit" "$(value_in "$LOCK" navia_commit)" "$HEAD_SHA"
echo "ok - $CASE"

# --release 2.3.0, whose tag names TAG_COMMIT. The release has its files by the names the release
# workflow gives them.
# The tag is read with the real git ls-remote from local repositories that stand in for github.com:
# TAG_REMOTE has v2.3.0 on an annotated tag, OTHER_REMOTE has it on another commit as a lightweight
# tag, and EMPTY_REMOTE has no such tag. The release is served from a file:// base.
make_tag_remote() {
    git init -q "$1"
    git -C "$1" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$2"
    if [ "$3" = annotated ]; then
        git -C "$1" -c user.name=t -c user.email=t@t tag -a v2.3.0 -m v2.3.0
    elif [ "$3" = lightweight ]; then
        git -C "$1" tag v2.3.0
    fi
}
make_tag_remote "$WORK/tag-remote" tagged annotated
make_tag_remote "$WORK/other-remote" other lightweight
make_tag_remote "$WORK/empty-remote" none none
TAG_COMMIT="$(git -C "$WORK/tag-remote" rev-parse 'v2.3.0^{commit}')"
FETCH_TEST_TAG_REMOTE="$WORK/tag-remote"
FETCH_TEST_RELEASE="$WORK/releases/v2.3.0"
mkdir -p "$FETCH_TEST_RELEASE"
cp "$BUILD/navia_coreFFI.xcframework.zip.checksum" "$FETCH_TEST_RELEASE/navia_coreFFI.xcframework-2.3.0.zip.checksum"
cp "$BUILD/navia_torFFI.xcframework.zip.checksum" "$FETCH_TEST_RELEASE/navia_torFFI.xcframework-2.3.0.zip.checksum"
cp "$PT_BUILD/NaviaPT.xcframework.zip.checksum" "$FETCH_TEST_RELEASE/NaviaPT.xcframework-2.3.0.zip.checksum"
cp "$BUILD/navia_core.swift" "$FETCH_TEST_RELEASE/navia_core-2.3.0.swift"
cp "$BUILD/navia_tor.swift" "$FETCH_TEST_RELEASE/navia_tor-2.3.0.swift"
copy "$BUILD/navia_coreFFI.xcframework.zip" "$FETCH_TEST_RELEASE/navia_coreFFI.xcframework-2.3.0.zip"
copy "$BUILD/navia_torFFI.xcframework.zip" "$FETCH_TEST_RELEASE/navia_torFFI.xcframework-2.3.0.zip"
copy "$PT_BUILD/NaviaPT.xcframework.zip" "$FETCH_TEST_RELEASE/NaviaPT.xcframework-2.3.0.zip"

CASE="--release refuses a version that is not <major>.<minor>.<patch>"
expect_refusal "is not <major>.<minor>.<patch>" --release 2.3

CASE="--release takes no --commit"
expect_refusal "--commit goes with --prebuilt only" --release 2.3.0 --commit "$COMMIT"

for asset in navia_tor-2.3.0.swift NaviaPT.xcframework-2.3.0.zip.checksum; do
    CASE="--release refuses a release without $asset"
    mv "$FETCH_TEST_RELEASE/$asset" "$WORK/$asset"
    expect_refusal "has no asset $asset" --release 2.3.0
    mv "$WORK/$asset" "$FETCH_TEST_RELEASE/$asset"
done

CASE="--release refuses a NaviaPT zip that does not match its checksum asset"
mv "$FETCH_TEST_RELEASE/NaviaPT.xcframework-2.3.0.zip.checksum" "$WORK/NaviaPT.release.checksum"
printf '%064d\n' 0 > "$FETCH_TEST_RELEASE/NaviaPT.xcframework-2.3.0.zip.checksum"
expect_refusal "but NaviaPT.xcframework.zip.checksum says" --release 2.3.0
mv "$WORK/NaviaPT.release.checksum" "$FETCH_TEST_RELEASE/NaviaPT.xcframework-2.3.0.zip.checksum"

CASE="--release refuses a tag that names no commit"
FETCH_TEST_TAG_REMOTE="$WORK/empty-remote" expect_refusal "names no commit" --release 2.3.0

CASE="--release pins the commit of the tag and the version of the release"
expect_install --release 2.3.0
expect_equal "navia_commit" "$(value_in "$LOCK" navia_commit)" "$TAG_COMMIT"
expect_equal "source" "$(value_in "$LOCK" source)" "release:2.3.0"
expect_equal "source in navia.installed" "$(value_in "$INSTALLED" source)" "release:2.3.0"
expect_equal "xcframework_zip_checksum" "$(value_in "$LOCK" xcframework_zip_checksum)" "$CHECKSUM"
expect_equal "tor_xcframework_zip_checksum" "$(value_in "$LOCK" tor_xcframework_zip_checksum)" "$TOR_CHECKSUM"
expect_equal "pt_xcframework_zip_checksum" "$(value_in "$LOCK" pt_xcframework_zip_checksum)" "$PT_CHECKSUM"
expect_equal "navia_tor_swift_sha256" "$(value_in "$LOCK" navia_tor_swift_sha256)" "$TOR_SWIFT_SHA256"
echo "ok - $CASE"

CASE="--release --locked installs a release of what navia.lock pins and refuses another commit"
expect_install --release 2.3.0 --locked
FETCH_TEST_TAG_REMOTE="$WORK/other-remote" expect_refusal "this build is not a build of what navia.lock pins" --release 2.3.0 --locked

# A release asset replaced after the lock was written: the same API and commit, other bytes, with
# the checksum asset replaced to match. The rezipped files are such a pair.
for pair in "navia_coreFFI:$REZIPPED" "navia_torFFI:$REZIPPED" "NaviaPT:$REZIPPED_PT"; do
    name="${pair%%:*}"
    replacement="${pair#*:}"
    CASE="--release --locked refuses a release whose $name zip and checksum were replaced"
    for suffix in zip zip.checksum; do
        mv "$FETCH_TEST_RELEASE/$name.xcframework-2.3.0.$suffix" "$WORK/release-original.$name.$suffix"
        cp "$replacement/$name.xcframework.$suffix" "$FETCH_TEST_RELEASE/$name.xcframework-2.3.0.$suffix"
    done
    expect_refusal "this build is not a build of what navia.lock pins" --release 2.3.0 --locked
    for suffix in zip zip.checksum; do
        mv "$WORK/release-original.$name.$suffix" "$FETCH_TEST_RELEASE/$name.xcframework-2.3.0.$suffix"
    done
done

CASE="a build installs only if navia.lock pins it, unless --update-lock says to write the lock"
LOCK_BEFORE="$(cat "$LOCK")"
FETCH_TEST_DEFAULT_LOCK=1 FETCH_TEST_TAG_REMOTE="$WORK/other-remote" \
    expect_refusal "this build is not a build of what navia.lock pins; --update-lock" --release 2.3.0
FETCH_TEST_DEFAULT_LOCK=1 expect_install --release 2.3.0
expect_equal "navia.lock" "$(cat "$LOCK")" "$LOCK_BEFORE"
FETCH_TEST_DEFAULT_LOCK=1 expect_refusal "--locked and --update-lock exclude each other" \
    --release 2.3.0 --locked --update-lock
echo "ok - $CASE"

echo "All fetch.sh tests passed"
