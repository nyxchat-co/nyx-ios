#!/bin/bash

# Keeps the navia part of THIRD_PARTY_NOTICES.md in step with the navia release this app pins.
#
# navia publishes THIRD_PARTY_NOTICES.md with every release. The text of it from "Rust crates of
# navia" to the end of "Go modules of go-pt" is copied into THIRD_PARTY_NOTICES.md between
# <!-- navia:begin --> and <!-- navia:end -->; the rest of the file is written by hand.
# Packages/NyxKit/Sources/NyxTor/Resources/Licenses/GoPT-LICENSES.md and GoPT-LICENSE-TEXTS.txt, the
# bundled go-pt notices, are copies of the release's go-pt-LICENSES.md and go-pt-LICENSE-TEXTS.txt.
# The pin is `source=release:<version>` in Vendor/Navia/navia.lock; the release is the tag
# v<version> of NAVIA_REPO.
#
# Modes:
#   --write   replace the text between the markers and the two bundled files
#   --check   fail when any of them differs from the release (CI)
#
# Usage: scripts/notices/sync-navia.sh --write|--check
#
# NAVIA_REPO (default nyxchat-co/navia) and NAVIA_RELEASE_BASE (default the GitHub releases
# download URL; holds <tag>/<asset>, may be a file:// directory) say where the release is.

set -euo pipefail

case "${1:-}" in
    --write|--check) MODE="${1#--}" ;;
    --help|-h)
        sed -n '3,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'
        exit 0
        ;;
    *)
        echo "usage: $0 --write|--check" >&2
        exit 2
        ;;
esac

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NAVIA_REPO="${NAVIA_REPO:-nyxchat-co/navia}"
NAVIA_RELEASE_BASE="${NAVIA_RELEASE_BASE:-https://github.com/$NAVIA_REPO/releases/download}"

fail() {
    echo "sync-navia: $*" >&2
    exit 1
}

VERSION="$(sed -n 's/^source=release:\([0-9][0-9.]*\)$/\1/p' "$ROOT/Vendor/Navia/navia.lock")"
[ -n "$VERSION" ] || fail "Vendor/Navia/navia.lock does not pin a release (source=release:<version>)"
TAG="v$VERSION"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# download <asset> <file>
download() {
    curl -fsSL --retry 3 -o "$2" "$NAVIA_RELEASE_BASE/$TAG/$1" \
        || fail "release $TAG of $NAVIA_REPO has no asset $1"
}

LICENSES_DIR="$ROOT/Packages/NyxKit/Sources/NyxTor/Resources/Licenses"
download THIRD_PARTY_NOTICES.md "$WORK/navia.md"
download go-pt-LICENSES.md "$WORK/GoPT-LICENSES.md"
download go-pt-LICENSE-TEXTS.txt "$WORK/GoPT-LICENSE-TEXTS.txt"

python3 -I - "$MODE" "$ROOT/THIRD_PARTY_NOTICES.md" "$WORK/navia.md" "$TAG" <<'PY'
import re
import sys

mode, target, source, tag = sys.argv[1:5]
begin, end = "<!-- navia:begin -->\n", "<!-- navia:end -->\n"

src = open(source, encoding="utf-8").read()
start = src.index("## Rust crates of navia\n")
go = src.index("## Go modules of go-pt\n")
nxt = re.compile(r"^## ", re.M).search(src, go + 1)
block = src[start:nxt.start() if nxt else len(src)].rstrip("\n") + "\n\n"

text = open(target, encoding="utf-8").read()
if text.count(begin) != 1 or text.count(end) != 1:
    sys.exit("sync-navia: THIRD_PARTY_NOTICES.md needs one <!-- navia:begin --> and one <!-- navia:end -->")
head, rest = text.split(begin)
old, tail = rest.split(end)
if mode == "check":
    if old != block:
        sys.exit(f"sync-navia: THIRD_PARTY_NOTICES.md differs from the notices of navia {tag}; run scripts/notices/sync-navia.sh --write")
    print(f"sync-navia: THIRD_PARTY_NOTICES.md matches navia {tag}")
else:
    open(target, "w", encoding="utf-8").write(head + begin + block + end + tail)
    print(f"sync-navia: THIRD_PARTY_NOTICES.md written from navia {tag}")
PY

for file in GoPT-LICENSES.md GoPT-LICENSE-TEXTS.txt; do
    if [ "$MODE" = write ]; then
        cp "$WORK/$file" "$LICENSES_DIR/$file"
        echo "sync-navia: $file written from navia $TAG"
    else
        cmp -s "$WORK/$file" "$LICENSES_DIR/$file" \
            || fail "$file differs from the one of navia $TAG; run scripts/notices/sync-navia.sh --write"
        echo "sync-navia: $file matches navia $TAG"
    fi
done
