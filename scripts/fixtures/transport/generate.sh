#!/bin/bash

# Writes the transport fixtures of Packages/NyxCore/Tests/Fixtures by running nyx-android's own
# code on the JVM, as nyx-android's unit tests run it:
#
#   org_json_fixture.json, mediator_envelope_fixture.json, inbound_message_json_fixture.json,
#   mediator_direct_frame_fixture.json, mediator_plaintext_fixture.json, wire_limits_fixture.json,
#   reply_to_fixture.json, link_preview_fixture.json, body_whistle_accept.json
#
# TransportFixtures.kt holds the inputs. It is compiled with the nyx-android sources of the
# transport frames (MediatorEnvelope, InboundMessageJson, MediatorDirectFrame and the types they
# use) and of a reply's body (ReplyToCodec, JsonText, LinkPreviewCodec) and run against Android's own org.json, from the android-all jar that Robolectric 4.16 runs
# nyx-android's unit tests with, on JDK 17, the JDK nyx-android's CI runs them on. Logger.kt stands
# in for nyx-android's Logger, which needs android.util.Log. The plaintext builders and the accept
# body in TransportFixtures.kt are copies of private functions and of a unit test's builder; the run
# fails when the nyx-android source no longer holds the lines they were copied from.
#
# The source tree must be nyx-android at the pinned commit with no change, so the fixtures cannot be
# written from, or checked against, whatever the checkout happens to hold.
#
# Usage:
#   scripts/fixtures/transport/generate.sh [--android PATH]          write the fixtures
#   scripts/fixtures/transport/generate.sh --check [--android PATH]  exit 1 if a fixture would change
#
# PATH defaults to the sibling checkout ../nyx-android. Needs no network: the jars come from the
# Maven and Gradle caches a nyx-android unit test run fills (~/.m2 and ~/.gradle), and JDK 17 from
# /usr/libexec/java_home or JAVA17_HOME. Exit codes: 0 up to date (or written), 1 a fixture would
# change or no longer matches its PROVENANCE.md row (--check), 2 an input cannot be found, the
# source tree is not the pinned one, or the run fails.

set -euo pipefail

pin="fd6a19a2505756f4d24f8f17d1fd937bf1766a38"

repo="$(cd "$(dirname "$0")/../../.." && pwd)"
here="$repo/scripts/fixtures/transport"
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
okio="$(jar "$gradle/com.squareup.okio/okio-jvm/3.16.4" 'okio-jvm-3.16.4.jar')"
stdlib="$(jar "$gradle/org.jetbrains.kotlin/kotlin-stdlib/2.2.10" 'kotlin-stdlib-2.2.10.jar')"
compiler="$(jar "$gradle/org.jetbrains.kotlin/kotlin-compiler-embeddable/2.2.10" 'kotlin-compiler-embeddable-2.2.10.jar')"
compiler_cp="$compiler:$stdlib"
compiler_cp+=":$(jar "$gradle/org.jetbrains.kotlin/kotlin-script-runtime/2.2.10" 'kotlin-script-runtime-2.2.10.jar')"
# The Gradle cache holds no kotlin-reflect 2.2.10; the compiler runs on 1.6.10, as the backup
# script's does
compiler_cp+=":$(jar "$gradle/org.jetbrains.kotlin/kotlin-reflect/1.6.10" 'kotlin-reflect-1.6.10.jar')"
compiler_cp+=":$(jar "$gradle/org.jetbrains.kotlin/kotlin-daemon-embeddable/2.2.10" 'kotlin-daemon-embeddable-2.2.10.jar')"
compiler_cp+=":$(jar "$gradle/org.jetbrains.intellij.deps/trove4j/1.0.20200330" 'trove4j-1.0.20200330.jar')"
compiler_cp+=":$(jar "$gradle/org.jetbrains.kotlinx/kotlinx-coroutines-core-jvm/1.10.2" 'kotlinx-coroutines-core-jvm-1.10.2.jar')"
compiler_cp+=":$(jar "$gradle/org.jetbrains/annotations/13.0" 'annotations-13.0.jar')"

main="$android/app/src/main/java/com/nyx/nyxchat"
sources=(
  "$main/data/websocket/MediatorEnvelope.kt"
  "$main/data/websocket/InboundMessageJson.kt"
  "$main/data/websocket/control/MediatorDirectFrame.kt"
  "$main/data/websocket/control/MediatorSession.kt"
  "$main/data/navia/WireLimits.kt"
  "$main/domain/model/MessageText.kt"
  "$main/domain/model/MessageId.kt"
  "$main/domain/model/JsonText.kt"
  "$main/domain/model/ReplyTo.kt"
  "$main/domain/model/ReplyToCodec.kt"
  "$main/domain/model/LinkPreview.kt"
  "$main/domain/model/LinkPreviewCodec.kt"
  "$main/domain/model/InboundBodySize.kt"
  "$main/domain/model/InboundReceivedAt.kt"
  "$main/domain/websocket/model/AdvertiseAttrs.kt"
  "$main/domain/websocket/model/DidClass.kt"
  "$main/domain/websocket/model/FrameTooLargeException.kt"
  "$main/domain/websocket/model/MediatorFeature.kt"
  "$main/domain/websocket/model/NackCode.kt"
  "$main/domain/websocket/model/WakeType.kt"
  "$here/Logger.kt"
  "$here/TransportFixtures.kt"
)
for source in "${sources[@]}"; do
  [ -f "$source" ] || fail "missing source: $source"
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/classes" "$work/out"

"$java17/bin/java" -cp "$compiler_cp" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler \
  -no-stdlib -no-reflect -jvm-target 17 -nowarn \
  -cp "$android_all:$okio:$stdlib" -d "$work/classes" "${sources[@]}" ||
  fail "TransportFixtures.kt does not compile against $android"

"$java17/bin/java" -cp "$work/classes:$android_all:$okio:$stdlib" TransportFixturesKt "$android" "$work/out" ||
  fail "TransportFixtures.kt failed"

names=(
  org_json_fixture.json
  mediator_envelope_fixture.json
  inbound_message_json_fixture.json
  mediator_direct_frame_fixture.json
  mediator_plaintext_fixture.json
  wire_limits_fixture.json
  reply_to_fixture.json
  link_preview_fixture.json
  body_whistle_accept.json
)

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
  for name in "${names[@]}"; do
    row="$(recorded "$name")"
    [ -n "$row" ] || fail "PROVENANCE.md has no sha256 row for $name"
    actual="$(shasum -a 256 "$fixtures/$name" | cut -d' ' -f1)"
    if [ "$row" != "$actual" ]; then
      echo "$name does not match its PROVENANCE.md row ($actual)" >&2
      changed=true
    fi
  done
  $changed && exit 1
  echo "transport fixtures up to date with $android"
else
  for name in "${names[@]}"; do
    cp "$work/out/$name" "$fixtures/$name"
  done
  echo "wrote ${#names[@]} transport fixtures from $android"
fi
