#!/usr/bin/env python3
"""Validates the mediator's onion hosts of a build and writes the App Transport Security exceptions
for exactly those hosts into the built Info.plist.

The hosts are the build setting MEDIATOR_ONION_HOSTS (Config/Mediator.xcconfig): a comma separated
list, the live address first, then the cold spare. Whistles reach
the mediator's onion service over `http://<host>` and `ws://<host>`: Tor's circuit and the onion
address authenticate and encrypt the stream, and ATS sees cleartext, which it refuses unless an
exception names the host. An Info.plist dictionary key cannot take a build setting, so the
exceptions are written here, after the plist has been processed, and the build refuses a list that
does not pass the rules of `OnionHosts` (Packages/NyxCore/Sources/NyxOnion) so that a build whose
list the app would drop is never made.

Usage:
    onion_hosts.py check "<hosts>"
    onion_hosts.py apply <built Info.plist> "<hosts>"

`check` prints nothing and exits 0 for a valid list (an empty one is valid: the build carries no
onion host and Tor never starts), and exits 1 with the reason otherwise. `apply` does the same
check, then replaces NSAppTransportSecurity > NSExceptionDomains of the plist with one entry per
host (cleartext HTTP allowed for that host, no subdomains), and leaves every other key of the
dictionary, NSPinnedDomains included, as it was. An empty list removes NSExceptionDomains. Neither
mode prints a host.

Usage of the tests: python3 -m unittest discover -s scripts/tor
"""

from __future__ import annotations

import hashlib
import plistlib
import sys
from pathlib import Path

MAX_HOSTS = 8
SUFFIX = ".onion"
LABEL_LENGTH = 56
KEY_BYTES = 32
CHECKSUM_BYTES = 2
VERSION = 3
BASE32 = "abcdefghijklmnopqrstuvwxyz234567"
# The characters Kotlin's and Swift's trim() take off an entry: ASCII control characters and
# blanks, and the Unicode spaces `Character.isWhitespace` knows. The list is cut at ASCII commas.
BLANKS = "".join(chr(c) for c in range(0x21)) + "                 　"


class InvalidHosts(Exception):
    """The list is not valid. The message names the reason and the position, never a host."""


def _is_v3(entry: str) -> bool:
    if not entry.endswith(SUFFIX) or len(entry) != LABEL_LENGTH + len(SUFFIX):
        return False
    label = entry[:LABEL_LENGTH]
    if any(ch not in BASE32 for ch in label):
        return False
    bits = "".join(f"{BASE32.index(ch):05b}" for ch in label)
    decoded = bytes(int(bits[i : i + 8], 2) for i in range(0, len(bits) - len(bits) % 8, 8))
    key = decoded[:KEY_BYTES]
    checksum = decoded[KEY_BYTES : KEY_BYTES + CHECKSUM_BYTES]
    version = decoded[KEY_BYTES + CHECKSUM_BYTES]
    if version != VERSION:
        return False
    expected = hashlib.sha3_256(b".onion checksum" + key + bytes([version])).digest()
    return expected[:CHECKSUM_BYTES] == checksum


def parse(raw: str) -> list[str]:
    """The hosts of `raw`, in order; the same rules as `OnionHosts.parse`."""
    if not raw.strip(BLANKS):
        return []
    entries = [part.strip(BLANKS) for part in raw.split(",")]
    if len(entries) > MAX_HOSTS:
        raise InvalidHosts(f"more than {MAX_HOSTS} onion hosts")
    for position, entry in enumerate(entries, start=1):
        if not entry:
            raise InvalidHosts(f"entry {position} is empty (a doubled or trailing comma)")
        if not _is_v3(entry):
            raise InvalidHosts(f"entry {position} is not a version 3 onion address")
    if len(set(entries)) != len(entries):
        raise InvalidHosts("an onion host is listed twice")
    return entries


def apply(plist_path: Path, raw: str) -> None:
    """Writes the exceptions for the hosts of `raw` into the plist at `plist_path`."""
    hosts = parse(raw)
    data = plist_path.read_bytes()
    plist = plistlib.loads(data)
    fmt = plistlib.FMT_BINARY if data.startswith(b"bplist") else plistlib.FMT_XML
    ats = plist.setdefault("NSAppTransportSecurity", {})
    if hosts:
        ats["NSExceptionDomains"] = {
            host: {
                "NSExceptionAllowsInsecureHTTPLoads": True,
                "NSIncludesSubdomains": False,
            }
            for host in hosts
        }
    else:
        ats.pop("NSExceptionDomains", None)
    plist_path.write_bytes(plistlib.dumps(plist, fmt=fmt, sort_keys=False))


def main(argv: list[str]) -> int:
    try:
        if len(argv) == 3 and argv[1] == "check":
            parse(argv[2])
        elif len(argv) == 4 and argv[1] == "apply":
            apply(Path(argv[2]), argv[3])
        else:
            print(__doc__.split("Usage:")[1].split("`check`")[0].strip(), file=sys.stderr)
            return 2
    except InvalidHosts as error:
        print(f"error: MEDIATOR_ONION_HOSTS is not valid: {error}", file=sys.stderr)
        return 1
    except (OSError, plistlib.InvalidFileException) as error:
        print(f"error: {type(error).__name__}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
