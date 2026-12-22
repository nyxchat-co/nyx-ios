"""Tests of onion_hosts.py: the rules that match `OnionHosts`, and the ATS exceptions written into a
built Info.plist.

Usage: python3 -m unittest discover -s scripts/tor
"""

from __future__ import annotations

import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from onion_hosts import InvalidHosts, apply, parse

SCRIPT = Path(__file__).with_name("onion_hosts.py")

# The fixtures of the Swift and Kotlin tests: real version 3 addresses of fixed keys.
LIVE = "fc5cbqcbiwv3tdg4gt57zrsagc776cg4xsrfsprjg4lbhmouniuc6iid.onion"
SPARE = "udqdm3b4sz3rjn272qojdnnzvoi7qhmucpa3drjzmncxfas26x5efuid.onion"
THIRD = "enbfu2zj4s25sj7posflvikbemyhnxvlujgvtds2nnvupbwqebeewgqd.onion"
DUCKDUCKGO = "duckduckgogg42xjoc72x3sjasowoarfbgcmvfimaftt6twagswzczad.onion"


class ParseTests(unittest.TestCase):
    def test_blank_is_no_host(self) -> None:
        for raw in ["", "   ", "\n", " "]:
            self.assertEqual(parse(raw), [])

    def test_live_and_spare_in_order_with_blanks_ignored(self) -> None:
        self.assertEqual(parse(f"  {LIVE} ,\t{SPARE}  "), [LIVE, SPARE])

    def test_a_published_address_passes(self) -> None:
        self.assertEqual(parse(DUCKDUCKGO), [DUCKDUCKGO])

    def test_what_is_not_a_v3_address_is_refused(self) -> None:
        bad = [
            "example.com",
            "mediator.nyxchat.co",
            LIVE[:-6],
            f"http://{LIVE}",
            f"{LIVE}:80",
            f"www.{LIVE}",
            LIVE.upper(),
            LIVE[1:],
            "a" + LIVE,
            "expyuzz4wqqyqhjn.onion",
            "é" * 56 + ".onion",
        ]
        for entry in bad:
            with self.assertRaises(InvalidHosts, msg=entry[:12]):
                parse(f"{entry},{SPARE}")

    def test_every_single_character_change_breaks_the_address(self) -> None:
        for index in range(56):
            changed = list(LIVE)
            changed[index] = "b" if LIVE[index] == "a" else "a"
            with self.assertRaises(InvalidHosts, msg=str(index)):
                parse("".join(changed))

    def test_empty_entries_repeats_and_too_many_are_refused(self) -> None:
        for raw in [",", f"{LIVE},", f",{LIVE}", f"{LIVE},,{SPARE}", f"{LIVE}, ,{SPARE}"]:
            with self.assertRaises(InvalidHosts):
                parse(raw)
        with self.assertRaises(InvalidHosts):
            parse(f"{LIVE},{LIVE}")
        with self.assertRaises(InvalidHosts):
            parse(",".join([LIVE, SPARE, THIRD] * 3))

    def test_the_refusal_names_no_host(self) -> None:
        try:
            parse(f"{LIVE}x")
        except InvalidHosts as error:
            self.assertNotIn(LIVE[:20], str(error))


class ApplyTests(unittest.TestCase):
    def setUp(self) -> None:
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.path = Path(self.folder.name) / "Info.plist"

    def write(self, plist: dict, fmt: int = plistlib.FMT_XML) -> None:
        self.path.write_bytes(plistlib.dumps(plist, fmt=fmt))

    def read(self) -> dict:
        return plistlib.loads(self.path.read_bytes())

    def test_exceptions_for_exactly_the_hosts_and_the_pins_stay(self) -> None:
        pins = {"mediator.nyxchat.co": {"NSIncludesSubdomains": False}}
        self.write({"CFBundleName": "Nyx", "NSAppTransportSecurity": {"NSPinnedDomains": pins}})

        apply(self.path, f"{LIVE},{SPARE}")

        ats = self.read()["NSAppTransportSecurity"]
        self.assertEqual(ats["NSPinnedDomains"], pins)
        self.assertEqual(sorted(ats["NSExceptionDomains"]), sorted([LIVE, SPARE]))
        for entry in ats["NSExceptionDomains"].values():
            self.assertEqual(
                entry,
                {"NSExceptionAllowsInsecureHTTPLoads": True, "NSIncludesSubdomains": False},
            )
        self.assertNotIn("NSAllowsArbitraryLoads", ats)
        self.assertEqual(self.read()["CFBundleName"], "Nyx")

    def test_applying_again_replaces_the_exceptions(self) -> None:
        self.write({"NSAppTransportSecurity": {}})
        apply(self.path, f"{LIVE},{SPARE}")

        apply(self.path, THIRD)

        self.assertEqual(list(self.read()["NSAppTransportSecurity"]["NSExceptionDomains"]), [THIRD])

    def test_an_empty_list_leaves_no_exception(self) -> None:
        self.write({"NSAppTransportSecurity": {}})
        apply(self.path, LIVE)

        apply(self.path, "")

        self.assertNotIn("NSExceptionDomains", self.read()["NSAppTransportSecurity"])

    def test_a_binary_plist_stays_binary(self) -> None:
        self.write({"NSAppTransportSecurity": {}}, fmt=plistlib.FMT_BINARY)

        apply(self.path, LIVE)

        self.assertTrue(self.path.read_bytes().startswith(b"bplist"))

    def test_an_invalid_list_leaves_the_plist_alone(self) -> None:
        self.write({"NSAppTransportSecurity": {}})
        before = self.path.read_bytes()

        with self.assertRaises(InvalidHosts):
            apply(self.path, "example.com")

        self.assertEqual(self.path.read_bytes(), before)


class CommandLineTests(unittest.TestCase):
    def run_script(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, "-I", str(SCRIPT), *args], capture_output=True, text=True, check=False
        )

    def test_check_passes_and_prints_nothing(self) -> None:
        for raw in ["", f"{LIVE},{SPARE}"]:
            result = self.run_script("check", raw)
            self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))

    def test_check_fails_with_the_reason_and_no_host(self) -> None:
        result = self.run_script("check", f"{LIVE},{LIVE}")

        self.assertEqual(result.returncode, 1)
        self.assertIn("MEDIATOR_ONION_HOSTS", result.stderr)
        self.assertNotIn(LIVE[:20], result.stderr + result.stdout)

    def test_wrong_usage_is_status_2(self) -> None:
        self.assertEqual(self.run_script().returncode, 2)
        self.assertEqual(self.run_script("apply", "x").returncode, 2)


if __name__ == "__main__":
    unittest.main()
