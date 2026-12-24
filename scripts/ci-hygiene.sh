#!/bin/bash

# Repository hygiene checks for pull requests:
#
#   paths     no tracked file that belongs to local tooling or holds credentials (see DENIED below)
#   messages  no commit message in BASE..HEAD carries a tool trailer or footer
#   schema    a database schema newer than the one at launch has a migration for every step from it
#
# Usage: scripts/ci-hygiene.sh paths
#        scripts/ci-hygiene.sh messages <base-ref> [head-ref]
#        scripts/ci-hygiene.sh schema
#
# Prints file names or commit ids only, never matched text.

set -euo pipefail

DENIED='(^|/)(\.claude|\.cursor|\.codebase-memory|\.idea|\.session-artifact[s]|lessons|xcuserdata)(/|$)|(^|/)(CLAUDE\.md|HANDOF[F][^/]*|\.env|local\.properties|keystore\.properties|signing\.properties|google-services\.json|GoogleService-Info\.plist|processing-register\.md|\.DS_Store)$|\.(jks|keystore|p8|p12|mobileprovision)$'

paths() {
    local hits
    hits="$(git ls-files | grep -E "$DENIED" || true)"
    if [ -n "$hits" ]; then
        echo "FAIL: tracked files that must not be in the repository:" >&2
        echo "$hits" >&2
        return 1
    fi
    echo "OK: no denied paths"
}

messages() {
    local base="$1" head="${2:-HEAD}" bad="" sha
    for sha in $(git rev-list "$base..$head"); do
        if git log -1 --format=%B "$sha" | grep -qiE 'co-authored-b[y]:|claude-sessio[n]|generated wit[h]|anthropi[c]'; then
            bad="$bad$sha"$'\n'
        fi
    done
    if [ -n "$bad" ]; then
        echo "FAIL: commit messages with a tool trailer or footer:" >&2
        echo "$bad" >&2
        return 1
    fi
    echo "OK: commit messages are clean"
}

# The schema version the first public release shipped. It never changes: every install since then has data to keep.
LAUNCH_SCHEMA=41
DATABASE=Packages/NyxKit/Sources/NyxPersistence/Schema/AppDatabaseSchema.swift

schema() {
    local version from code status=0
    version="$(sed -nE 's/^  static let version = ([0-9]+)$/\1/p' "$DATABASE")"
    if ! [[ "$version" =~ ^[0-9]+$ ]] || [ "$version" -lt "$LAUNCH_SCHEMA" ]; then
        echo "FAIL: no schema version of $LAUNCH_SCHEMA or later in $DATABASE" >&2
        return 1
    fi
    code="$(git grep -hE 'Migration\(|\.erase\(\)' -- 'Packages/NyxKit/Sources/NyxPersistence/*.swift' | grep -vE '^[[:space:]]*//' || true)"
    for ((from = LAUNCH_SCHEMA; from < version; from++)); do
        if ! grep -qE "Migration\(from: $from, to: $((from + 1))[^0-9]" <<< "$code"; then
            echo "FAIL: the schema is at version $version, and there is no Migration(from: $from, to: $((from + 1)))" >&2
            status=1
        fi
    done
    if [ "$version" -gt "$LAUNCH_SCHEMA" ] && grep -q '\.erase()' <<< "$code"; then
        echo "FAIL: the schema is at version $version, and a database of an earlier version is still erased" >&2
        status=1
    fi
    [ "$status" -eq 0 ] && echo "OK: schema version $version can be reached from $LAUNCH_SCHEMA"
    return "$status"
}

case "${1:-}" in
    paths) paths ;;
    schema) schema ;;
    messages) [ -n "${2:-}" ] || { echo "usage: $0 messages <base-ref> [head-ref]" >&2; exit 2; }; messages "$2" "${3:-HEAD}" ;;
    *) echo "usage: $0 paths | schema | messages <base-ref> [head-ref]" >&2; exit 2 ;;
esac
