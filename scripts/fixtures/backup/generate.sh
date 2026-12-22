#!/bin/bash

# Writes the backup fixtures of Packages/NyxCore/Tests/Fixtures by running nyx-android's own archive
# code on the JVM, as nyx-android's unit tests run it:
#
#   backup_archive_fixture.json
#
# BackupFixtures.kt holds the inputs. It is compiled with the nyx-android sources of the archive
# (ArchiveHeader, ArchiveWriter, ArchiveReader, RowCodec, ExportScope, BackupPrefs, RestoreMarker,
# Argon2Params, RecoveryPhrase, backupFileName, ThemeMode and PrivacyLevel) and run against Tink's own
# AesGcmHkdfStreaming, from tink-android 1.23.0 (the version nyx-android builds with), and against
# Android's own org.json, from the android-all jar that Robolectric 4.16 runs nyx-android's unit
# tests with (plus Robolectric's sandbox jar, which names an interface the instrumented framework
# classes implement), on JDK 17, the JDK nyx-android's CI runs them on. The stubs in stubs/ stand
# in for the classes of nyx-android that need a keystore or Room (UserPreferences, ThemeModeStore,
# AccountDao, AccountEntity, ProfileCodec, MediatorRouteStore, Logger, RoomDatabase, SimpleSQLiteQuery, ConversationMapper) and for
# android.util.Base64, which cannot initialise outside Robolectric's sandbox. The private code of
# BackupCrypto, BackupExporter and NaviaManager is copied into BackupFixtures.kt; the run fails when
# the nyx-android source no longer holds the lines a copy was taken from. The Argon2id step is
# Navia's, which has no JVM build: the passphrase is the first recovery phrase of nyx-android's
# recovery_phrase_fixture.json, built by RecoveryPhrase from its entropy, and its key is the one
# that file holds.
#
# ios_archive_fixture.bin is written by the Swift test BackupArchiveFixtureTests, not by this
# script. The script reads it with nyx-android's ArchiveHeader, Tink and ArchiveReader and holds its
# records to the ones the fixture lists, in both modes, so a build of iOS that writes bytes Android
# cannot read stops here.
#
# The source tree must be nyx-android at the pinned commit with no change, so the fixtures cannot be
# written from, or checked against, whatever the checkout happens to hold.
#
# Usage:
#   scripts/fixtures/backup/generate.sh [--android PATH]          write the fixture
#   scripts/fixtures/backup/generate.sh --check [--android PATH]  exit 1 if the fixture would change
#
# PATH defaults to the sibling checkout ../nyx-android. Needs no network: the jars come from the
# Maven and Gradle caches a nyx-android unit test run fills (~/.m2 and ~/.gradle), and JDK 17 from
# /usr/libexec/java_home or JAVA17_HOME. Exit codes: 0 up to date (or written), 1 a fixture would
# change or no longer matches its PROVENANCE.md row (--check), 2 an input cannot be found, the
# source tree is not the pinned one, or the run fails, including nyx-android failing to read
# ios_archive_fixture.bin. Nothing is skipped.

set -euo pipefail

pin="8e4ed6c118ecc1f257598ae58a6b2776a9ff8e3a"

repo="$(cd "$(dirname "$0")/../../.." && pwd)"
here="$repo/scripts/fixtures/backup"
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
[ "$head" = "$pin" ] || fail "nyx-android is at $head, not the pinned $pin"
status="$(git -C "$android" status --porcelain)" || fail "git status failed in $android"
[ -z "$status" ] || fail "nyx-android has uncommitted changes: $(printf '%s' "$status" | head -3 | tr '\n' ' ')"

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
sandbox="$(jar "$gradle/org.robolectric/sandbox/4.16" 'sandbox-4.16.jar')"
tink="$(jar "$gradle/com.google.crypto.tink/tink-android/1.23.0" 'tink-android-1.23.0.jar')"
inject="$(jar "$gradle/javax.inject/javax.inject/1" 'javax.inject-1.jar')"
stdlib="$(jar "$gradle/org.jetbrains.kotlin/kotlin-stdlib/2.2.10" 'kotlin-stdlib-2.2.10.jar')"
compiler="$(jar "$gradle/org.jetbrains.kotlin/kotlin-compiler-embeddable/2.2.10" 'kotlin-compiler-embeddable-2.2.10.jar')"
compiler_cp="$compiler:$stdlib"
compiler_cp+=":$(jar "$gradle/org.jetbrains.kotlin/kotlin-script-runtime/2.2.10" 'kotlin-script-runtime-2.2.10.jar')"
compiler_cp+=":$(jar "$gradle/org.jetbrains.kotlin/kotlin-reflect/1.6.10" 'kotlin-reflect-1.6.10.jar')"
compiler_cp+=":$(jar "$gradle/org.jetbrains.kotlin/kotlin-daemon-embeddable/2.2.10" 'kotlin-daemon-embeddable-2.2.10.jar')"
compiler_cp+=":$(jar "$gradle/org.jetbrains.intellij.deps/trove4j/1.0.20200330" 'trove4j-1.0.20200330.jar')"
compiler_cp+=":$(jar "$gradle/org.jetbrains.kotlinx/kotlinx-coroutines-core-jvm/1.10.2" 'kotlinx-coroutines-core-jvm-1.10.2.jar')"
compiler_cp+=":$(jar "$gradle/org.jetbrains/annotations/13.0" 'annotations-13.0.jar')"

main="$android/app/src/main/java/com/nyx/nyxchat"
sources=(
  "$main/data/backup/ArchiveHeader.kt"
  "$main/data/backup/ArchiveReader.kt"
  "$main/data/backup/ArchiveWriter.kt"
  "$main/data/backup/RowCodec.kt"
  "$main/data/backup/ExportScope.kt"
  "$main/data/backup/BackupPrefs.kt"
  "$main/data/backup/RestoreMarker.kt"
  "$main/domain/crypto/Argon2Params.kt"
  "$main/domain/model/ThemeMode.kt"
  "$main/domain/tor/model/PrivacyLevel.kt"
  "$main/domain/backup/BackupStreams.kt"
  "$main/domain/backup/RecoveryPhrase.kt"
  "$here/stubs/UserPreferences.kt"
  "$here/stubs/ThemeModeStore.kt"
  "$here/stubs/AccountDao.kt"
  "$here/stubs/AccountEntity.kt"
  "$here/stubs/ProfileCodec.kt"
  "$here/stubs/RoomDatabase.kt"
  "$here/stubs/SimpleSQLiteQuery.kt"
  "$here/stubs/ConversationMapper.kt"
  "$here/stubs/MediatorRouteStore.kt"
  "$here/stubs/Logger.kt"
  "$here/stubs/Base64.kt"
  "$here/BackupFixtures.kt"
)
for source in "${sources[@]}"; do
  [ -f "$source" ] || fail "missing source: $source"
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/classes" "$work/out"

run_cp="$work/classes:$android_all:$sandbox:$tink:$inject:$stdlib"

"$java17/bin/java" -cp "$compiler_cp" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler \
  -no-stdlib -no-reflect -jvm-target 17 -nowarn \
  -cp "$android_all:$sandbox:$tink:$inject:$stdlib" -d "$work/classes" "${sources[@]}" ||
  fail "BackupFixtures.kt does not compile against $android"

ios="$fixtures/ios_archive_fixture.bin"
run_args=("$android" "$work/out")
if [ -f "$ios" ]; then
  run_args+=("$ios")
elif $check; then
  fail "$ios is missing: run the Swift test BackupArchiveFixtureTests (swift test --filter BackupArchiveFixtureTests in Packages/NyxCore)"
else
  echo "note: $ios is not written yet; nyx-android has not read it" >&2
fi

"$java17/bin/java" -cp "$run_cp" BackupFixturesKt "${run_args[@]}" ||
  fail "BackupFixtures.kt failed"

names=(backup_archive_fixture.json)

# The sha256 PROVENANCE.md records for the file $1
recorded() {
  grep -F "\`$1\`" "$fixtures/PROVENANCE.md" | grep -Eo '`[0-9a-f]{64}`' | head -1 | tr -d '`'
}

if $check; then
  changed=false
  for name in "${names[@]}"; do
    if ! cmp -s "$work/out/$name" "$fixtures/$name"; then
      echo "$name would change" >&2
      changed=true
    fi
  done
  for name in "${names[@]}" ios_archive_fixture.bin; do
    row="$(recorded "$name")"
    [ -n "$row" ] || fail "PROVENANCE.md has no sha256 row for $name"
    actual="$(shasum -a 256 "$fixtures/$name" | cut -d' ' -f1)"
    if [ "$row" != "$actual" ]; then
      echo "$name does not match its PROVENANCE.md row ($actual)" >&2
      changed=true
    fi
  done
  $changed && exit 1
  echo "backup fixtures up to date with $android"
else
  for name in "${names[@]}"; do
    cp "$work/out/$name" "$fixtures/$name"
  done
  echo "wrote ${#names[@]} backup fixture from $android"
fi
