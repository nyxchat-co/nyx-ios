#!/bin/bash

# Writes the transfer fixture of Packages/NyxCore/Tests/Fixtures by running nyx-android's own code
# on the JVM, as nyx-android's unit tests run it:
#
#   transfer_fixture.json
#
# TransferFixtures.kt holds the inputs. It is compiled with the nyx-android sources of the
# device-to-device transfer (PairingCrypto, TransferQrPayload, TransferFraming, AddressPolicy, the
# constants of TransferServer and TransferClient, and the types they use) and run on JDK 17, the
# JDK nyx-android's CI runs its unit tests on, against the same libraries nyx-android links:
# Tink 1.23.0 (X25519 and HKDF), gson 2.13.2 (the strict reader of the QR text) and Android's own
# org.json from the android-all jar that Robolectric 4.16 runs nyx-android's unit tests with.
# Nothing is copied from nyx-android: every value in the fixture is what its code answers, for keys
# and secrets that the generator fixes.
#
# The nyx-android checkout must be clean and at the commit PINNED below; a checkout that holds
# other code would write fixtures of that code.
#
# Usage:
#   scripts/fixtures/transfer/generate.sh [--android PATH]          write the fixture
#   scripts/fixtures/transfer/generate.sh --check [--android PATH]  exit 1 if the fixture would
#                                                                   change or no longer matches the
#                                                                   sha256 of its row in PROVENANCE.md
#
# PATH defaults to the sibling checkout ../nyx-android. Needs no network: the jars come from the
# Maven and Gradle caches a nyx-android unit test run fills (~/.m2 and ~/.gradle), and JDK 17 from
# /usr/libexec/java_home or JAVA17_HOME. Exit codes: 0 up to date (or written), 1 the fixture would
# change (--check), 2 an input cannot be found, the checkout is dirty or off the pin, or the run
# fails. The build output goes to a temporary directory that is removed at the end.

set -euo pipefail

# The nyx-android commit the fixture is written from (1c941a7)
PINNED_COMMIT="1c941a7e60fe5b573d3e811b9b7adebd8df0a12c"

repo="$(cd "$(dirname "$0")/../../.." && pwd)"
here="$repo/scripts/fixtures/transfer"
fixtures="$repo/Packages/NyxCore/Tests/Fixtures"
android="$repo/../nyx-android"
check=false

while [ $# -gt 0 ]; do
  case "$1" in
    --check) check=true ;;
    --android) android="${2:?--android needs a path}"; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

fail() { echo "$1" >&2; exit 2; }

[ -d "$android/app/src/main/java/com/nyx/nyxchat" ] || fail "no nyx-android checkout at $android"
android="$(cd "$android" && pwd)"

head="$(git -C "$android" rev-parse HEAD 2>/dev/null)" || fail "$android is not a git checkout"
[ "$head" = "$PINNED_COMMIT" ] || fail "nyx-android is at $head, not at the pinned $PINNED_COMMIT"
[ -z "$(git -C "$android" status --porcelain --untracked-files=all 2>/dev/null)" ] || fail "the nyx-android tree at $android is not clean"

java17="${JAVA17_HOME:-$(/usr/libexec/java_home -v 17 2>/dev/null || true)}"
[ -x "$java17/bin/java" ] || fail "JDK 17 not found: set JAVA17_HOME"

# The one jar of $1 (a directory) whose name is $2, or a failure
jar() {
  local found
  found="$(find "$1" -name "$2" -not -name '*-sources.jar' 2>/dev/null | head -1)"
  [ -n "$found" ] || fail "$2 not found under $1; run nyx-android's unit tests once to fill the caches"
  echo "$found"
}

gradle="$HOME/.gradle/caches/modules-2/files-2.1"
android_all="$(jar "$HOME/.m2/repository/org/robolectric/android-all-instrumented/15-robolectric-13954326-i7" 'android-all-instrumented-15-robolectric-13954326-i7.jar')"
stdlib="$(jar "$gradle/org.jetbrains.kotlin/kotlin-stdlib/2.2.10" 'kotlin-stdlib-2.2.10.jar')"
coroutines="$(jar "$gradle/org.jetbrains.kotlinx/kotlinx-coroutines-core-jvm/1.10.2" 'kotlinx-coroutines-core-jvm-1.10.2.jar')"
tink="$(jar "$gradle/com.google.crypto.tink/tink-android/1.23.0" 'tink-android-1.23.0.jar')"
sandbox="$(jar "$gradle/org.robolectric/sandbox/4.16" 'sandbox-4.16.jar')"
gson="$(jar "$gradle/com.google.code.gson/gson/2.13.2" 'gson-2.13.2.jar')"
compiler="$(jar "$gradle/org.jetbrains.kotlin/kotlin-compiler-embeddable/2.2.10" 'kotlin-compiler-embeddable-2.2.10.jar')"
compiler_cp="$compiler:$stdlib"
compiler_cp+=":$(jar "$gradle/org.jetbrains.kotlin/kotlin-script-runtime/2.2.10" 'kotlin-script-runtime-2.2.10.jar')"
# The compiler only needs a kotlin-reflect of its own major line to run; 2.2.10 is not in every cache
reflect="$(find "$gradle/org.jetbrains.kotlin/kotlin-reflect/2.2.10" "$gradle/org.jetbrains.kotlin/kotlin-reflect/2.2.0" -name 'kotlin-reflect-2.2.*.jar' -not -name '*-sources.jar' 2>/dev/null | head -1 || true)"
[ -n "$reflect" ] || fail "kotlin-reflect 2.2.x not found under $gradle/org.jetbrains.kotlin/kotlin-reflect; run nyx-android's unit tests once to fill the caches"
compiler_cp+=":$reflect"
compiler_cp+=":$(jar "$gradle/org.jetbrains.kotlin/kotlin-daemon-embeddable/2.2.10" 'kotlin-daemon-embeddable-2.2.10.jar')"
compiler_cp+=":$(jar "$gradle/org.jetbrains.intellij.deps/trove4j/1.0.20200330" 'trove4j-1.0.20200330.jar')"
compiler_cp+=":$coroutines"
compiler_cp+=":$(jar "$gradle/org.jetbrains/annotations/13.0" 'annotations-13.0.jar')"

main="$android/app/src/main/java/com/nyx/nyxchat"
sources=(
  "$main/data/transfer/PairingCrypto.kt"
  "$main/data/transfer/TransferQrPayload.kt"
  "$main/data/transfer/TransferFraming.kt"
  "$main/data/transfer/AddressPolicy.kt"
  "$main/data/transfer/TransferStreams.kt"
  "$main/data/transfer/TransferServer.kt"
  "$main/data/transfer/TransferClient.kt"
  "$main/domain/transfer/TransferState.kt"
  "$main/domain/transfer/TransferTiming.kt"
  "$here/TransferFixtures.kt"
)
for source in "${sources[@]}"; do
  [ -f "$source" ] || fail "missing source: $source"
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/classes" "$work/out"

# Robolectric's sandbox holds the two interfaces the instrumented Android classes implement
runtime="$android_all:$sandbox:$tink:$gson:$coroutines:$stdlib"

"$java17/bin/java" -cp "$compiler_cp" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler \
  -no-stdlib -no-reflect -jvm-target 17 -nowarn \
  -cp "$runtime" -d "$work/classes" "${sources[@]}" ||
  fail "TransferFixtures.kt does not compile against $android"

"$java17/bin/java" -cp "$work/classes:$runtime" TransferFixturesKt "$android" "$work/out" ||
  fail "TransferFixtures.kt failed"

name="transfer_fixture.json"
[ -s "$work/out/$name" ] || fail "$name was not written"

if $check; then
  cmp -s "$work/out/$name" "$fixtures/$name" || { echo "$name would change" >&2; exit 1; }
  written="$(shasum -a 256 "$fixtures/$name" | cut -d' ' -f1)"
  grep -q "^| \`$name\` | .* | \`${PINNED_COMMIT:0:7}\` | \`$written\` |$" "$fixtures/PROVENANCE.md" ||
    fail "PROVENANCE.md has no row for $name at ${PINNED_COMMIT:0:7} with sha256 $written"
  echo "transfer fixture up to date with $android"
else
  cp "$work/out/$name" "$fixtures/$name"
  echo "wrote $name from $android: sha256 $(shasum -a 256 "$fixtures/$name" | cut -d' ' -f1)"
fi
