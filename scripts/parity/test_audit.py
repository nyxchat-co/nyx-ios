"""Tests of audit.py over an Android checkout and an iOS repository of their own.

Usage: python3 -m unittest discover -s scripts/parity
"""

from __future__ import annotations

import shutil
import tempfile
import unittest
from pathlib import Path

from audit import (
    BEGIN,
    END,
    MISSING,
    OTHER,
    SECTION_HEADING,
    InputError,
    audit,
    table,
    updated,
)

PARITY = """# Android to iOS parity

## Features

| # | Feature | iOS modules | Status | Android tests | iOS tests |
|---|---|---|---|---|---|
| F1 | Onboarding | M | S | WelcomeViewModelTest, OddlyPlacedTest | WelcomeViewModelTests |
| F2 | Lock and auth | M | S | | |

## Screens

Cases ported another way, or not ported:

- `ManifestTest`: the manifest has no counterpart. Its services are Android's.
- `HalfPortedTest`'s `one case`: kept on Android.

Ported, as the screen draws it:

- `LooksPortedTest`: a list whose lead-in says nothing of porting.

Not ported here: `ChannelTest`, since iOS has no channels. Not ported: the `one` case of
`ProseCaseTest`, as iOS has no such case.

Not portable, as iOS has no process:

- `DeviceCaseTest`, instrumented: its isolated process case.
- `WholeProcessTest`, all three cases: no process name to read.
- `UiImportsTest` and `DataImportsTest` scan the layers' imports; on iOS each layer is a target.

### Android test classes not portable

- `KeyboardTest`: iOS has no such keyboard
  request.
"""

WELCOME_TESTS = """import Testing

/// The welcome screen's logic: nyx-android's `WelcomeViewModelTest`.
struct WelcomeViewModelTests {
  @Test func starts() {}
}
"""

MENTIONING_TESTS = """import Testing

/// The banner half, which `MentionedTest` does not test. `NotPortedDocTest` is not ported here.
struct BannerTests {
  @Test("draws the banner") func draws() {}
}

/// The port of nyx-android's `OwnTest`. nyx-android's `LentTest` wrote the vectors.
struct OwnSuiteTests {}

/// The frames of nyx-android's `CaseNamedTest`, under its test names.
struct FrameTests {
  @Test(
    "reads a \\"frame\\""
  )
  func reads() {}
}
"""

DOC_CITED_TESTS = """import Testing

// A plain comment that names `UncitedTest` does not count.
struct HelperTests {}

/// The port of nyx-android's `RenamedTest`, under a name of its own.
@Suite(.timeLimit(.minutes(1)))
struct OtherNameTests {
  @Test func works() {}
}
"""


def write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def kotlin_test(name: str, case: str = "works") -> str:
    return f"class {name} {{\n    @Test\n    fun `{case}`() {{}}\n}}\n"


class AuditFixture:
    """An Android checkout and an iOS repository in a temporary folder."""

    def __init__(self, root: Path) -> None:
        self.android = root / "nyx-android"
        self.repo = root / "nyx-ios"
        tests = self.android / "app/src/test/java/com/nyx/nyxchat"
        write(tests / "ui/welcome/WelcomeViewModelTest.kt", kotlin_test("WelcomeViewModelTest"))
        write(tests / "ui/settings/OddlyPlacedTest.kt", kotlin_test("OddlyPlacedTest"))
        write(tests / "ui/login/RenamedTest.kt", kotlin_test("RenamedTest"))
        write(tests / "domain/call/CallModelTest.kt", kotlin_test("CallModelTest"))
        write(tests / "MergedTest.kt", kotlin_test("ManifestTest"))
        write(tests / "data/local/HalfPortedTest.kt", kotlin_test("HalfPortedTest"))
        write(tests / "data/local/LooksPortedTest.kt", kotlin_test("LooksPortedTest"))
        write(tests / "ui/notification/ChannelTest.kt", kotlin_test("ChannelTest"))
        write(tests / "ui/components/KeyboardTest.kt", kotlin_test("KeyboardTest"))
        write(tests / "data/repository/MessageRepositoryImplTest.kt", kotlin_test("X"))
        write(tests / "UncitedTest.kt", kotlin_test("UncitedTest"))
        write(tests / "util/NotATest.kt", "class NotATest { fun helper() {} }\n")
        write(tests / "ui/settings/MentionedTest.kt", kotlin_test("MentionedTest"))
        write(tests / "ui/settings/NotPortedDocTest.kt", kotlin_test("NotPortedDocTest"))
        write(tests / "data/LentTest.kt", kotlin_test("LentTest"))
        write(tests / "ui/chat/CaseNamedTest.kt", kotlin_test("CaseNamedTest", 'reads a "frame"'))
        write(tests / "data/DeviceCaseTest.kt", kotlin_test("DeviceCaseTest"))
        write(tests / "data/WholeProcessTest.kt", kotlin_test("WholeProcessTest"))
        write(tests / "architecture/UiImportsTest.kt", kotlin_test("UiImportsTest"))
        write(tests / "architecture/DataImportsTest.kt", kotlin_test("DataImportsTest"))
        write(tests / "data/ProseCaseTest.kt", kotlin_test("ProseCaseTest"))
        write(
            self.android / "app/src/androidTest/java/com/nyx/nyxchat/ui/NavigationTest.kt",
            "class NavigationTest {\n    @Test\n    fun opens_welcome() {}\n}\n",
        )
        write(self.repo / "docs/parity.md", PARITY)
        write(
            self.repo / "Packages/NyxKit/Tests/FeatureOnboardingTests/WelcomeTests.swift",
            WELCOME_TESTS,
        )
        write(
            self.repo / "Packages/NyxKit/Tests/FeatureLockTests/OtherNameTests.swift",
            DOC_CITED_TESTS,
        )
        write(
            self.repo / "Packages/NyxKit/Tests/FeatureChatTests/MentioningTests.swift",
            MENTIONING_TESTS,
        )
        write(
            self.repo / "Packages/NyxKit/Tests/NyxAppCoreTests/NavigationStackTests.swift",
            "/// nyx-android's androidTest `NavigationTest`.\nfinal class NavigationStackTests {\n"
            "  func test_opens_welcome() {}\n}\n",
        )
        # A UI test the Nyx scheme skips, so it runs in no gate and ports nothing
        write(
            self.repo / "NyxUITests/UncitedTests.swift",
            "final class UncitedTests {\n  func test_works() {}\n}\n",
        )
        write(
            self.repo / "Packages/NyxKit/Sources/NyxDomain/Navigation.swift",
            "/// `NavigationTest` named in a source file, not a test.\nstruct NavigationTests {}\n",
        )

    def rows(self) -> dict[str, tuple[str, str, str]]:
        """Each class's feature, source set and iOS side."""
        return {
            row.test.name: (row.feature, row.test.source_set, row.ios)
            for row in audit(self.android, self.repo)
        }


class AuditTestCase(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.fixture = AuditFixture(Path(directory.name))


class AndroidClassTests(AuditTestCase):
    def test_every_file_with_a_test_is_a_class_named_by_the_file(self) -> None:
        rows = self.fixture.rows()
        self.assertIn("MessageRepositoryImplTest", rows)
        self.assertIn("MergedTest", rows)
        self.assertNotIn("NotATest", rows)
        self.assertEqual(rows["NavigationTest"][1], "androidTest")
        self.assertEqual(rows["WelcomeViewModelTest"][1], "test")

    def test_feature_is_the_table_row_then_the_package_then_the_name(self) -> None:
        rows = self.fixture.rows()
        # The features table names it, whatever its package says
        self.assertEqual(rows["OddlyPlacedTest"][0], "F1")
        self.assertEqual(rows["RenamedTest"][0], "F2")
        self.assertEqual(rows["ChannelTest"][0], "F8")
        self.assertEqual(rows["KeyboardTest"][0], "F0.1")
        self.assertEqual(rows["MessageRepositoryImplTest"][0], "F4")
        self.assertEqual(rows["MergedTest"][0], OTHER)


class IosSideTests(AuditTestCase):
    def test_a_suite_named_after_the_class_ports_it(self) -> None:
        self.assertEqual(self.fixture.rows()["WelcomeViewModelTest"][2], "WelcomeViewModelTests")

    def test_a_suite_whose_doc_says_it_ports_the_class_ports_it(self) -> None:
        self.assertEqual(self.fixture.rows()["RenamedTest"][2], "OtherNameTests")

    def test_a_doc_that_only_mentions_the_class_ports_nothing(self) -> None:
        rows = self.fixture.rows()
        # "which `MentionedTest` does not test", in a suite with no case under its case names
        self.assertEqual(rows["MentionedTest"][2], MISSING)
        # "`NotPortedDocTest` is not ported here" is no port, and no reason either
        self.assertEqual(rows["NotPortedDocTest"][2], MISSING)

    def test_a_port_sentence_lends_nothing_to_the_next_sentence(self) -> None:
        self.assertEqual(self.fixture.rows()["LentTest"][2], MISSING)

    def test_a_suite_with_a_test_under_a_case_name_of_the_class_ports_it(self) -> None:
        rows = self.fixture.rows()
        # A Swift Testing name, its escapes read, over two lines
        self.assertEqual(rows["CaseNamedTest"][2], "FrameTests")
        # An XCTest method, `test_` and the case's name
        self.assertEqual(rows["NavigationTest"][2], "NavigationStackTests")

    def test_a_name_outside_a_suites_doc_or_outside_the_tests_ports_nothing(self) -> None:
        self.assertEqual(self.fixture.rows()["UncitedTest"][2], MISSING)

    def test_a_ui_test_the_scheme_skips_ports_nothing(self) -> None:
        # `NyxUITests` runs in no gate, so its suite and its case name count for no class
        self.assertEqual(self.fixture.rows()["UncitedTest"][2], MISSING)

    def test_the_list_of_not_portable_classes_gives_its_reason(self) -> None:
        self.assertEqual(
            self.fixture.rows()["KeyboardTest"][2],
            "not portable: iOS has no such keyboard request.",
        )

    def test_calls_are_out_of_scope(self) -> None:
        self.assertEqual(
            self.fixture.rows()["CallModelTest"][2], "not portable: calls are out of scope on iOS"
        )

    def test_an_item_of_a_not_ported_list_gives_its_first_sentence(self) -> None:
        self.assertEqual(
            self.fixture.rows()["MergedTest"][2], MISSING, "named by its file, not its class"
        )
        write(
            self.fixture.android / "app/src/test/java/com/nyx/nyxchat/ManifestTest.kt",
            kotlin_test("ManifestTest"),
        )
        self.assertEqual(
            self.fixture.rows()["ManifestTest"][2],
            "not portable: the manifest has no counterpart",
        )

    def test_a_case_of_a_class_or_a_list_that_ports_leaves_it_missing(self) -> None:
        rows = self.fixture.rows()
        self.assertEqual(rows["HalfPortedTest"][2], MISSING)
        self.assertEqual(rows["LooksPortedTest"][2], MISSING)

    def test_a_reason_about_one_case_leaves_the_class_missing(self) -> None:
        rows = self.fixture.rows()
        # "- `DeviceCaseTest`, instrumented: its isolated process case."
        self.assertEqual(rows["DeviceCaseTest"][2], MISSING)
        # "Not ported: the `one` case of `ProseCaseTest`"
        self.assertEqual(rows["ProseCaseTest"][2], MISSING)

    def test_an_item_about_the_whole_class_gives_its_reason(self) -> None:
        rows = self.fixture.rows()
        self.assertEqual(rows["WholeProcessTest"][2], "not portable: no process name to read")
        reason = (
            "not portable: `UiImportsTest` and `DataImportsTest` scan the layers' imports; on iOS"
            " each layer is a target"
        )
        self.assertEqual(rows["UiImportsTest"][2], reason)
        self.assertEqual(rows["DataImportsTest"][2], reason)

    def test_a_sentence_that_says_not_ported_gives_its_reason(self) -> None:
        self.assertEqual(
            self.fixture.rows()["ChannelTest"][2],
            "not portable: Not ported here: `ChannelTest`, since iOS has no channels",
        )

    def test_the_audits_own_table_gives_no_reason(self) -> None:
        parity = self.fixture.repo / "docs/parity.md"
        parity.write_text(
            parity.read_text(encoding="utf-8")
            + f"\n{BEGIN}\n\nNot ported: `UncitedTest`.\n\n{END}\n",
            encoding="utf-8",
        )
        self.assertEqual(self.fixture.rows()["UncitedTest"][2], MISSING)


class TableTests(AuditTestCase):
    def test_the_table_goes_at_the_end_once_then_in_place(self) -> None:
        rows = audit(self.fixture.android, self.fixture.repo)
        first = updated(PARITY, rows)
        second = updated(first, rows)

        self.assertTrue(first.startswith(PARITY.rstrip("\n")))
        self.assertIn(f"\n{SECTION_HEADING}\n\n{BEGIN}\n", first)
        self.assertTrue(first.endswith(f"{END}\n"))
        self.assertEqual(second, first)

    def test_the_table_counts_and_lists_every_class(self) -> None:
        rows = audit(self.fixture.android, self.fixture.repo)
        text = table(rows)

        self.assertIn(
            f"{len(rows)} Android test classes: 4 ported, 6 not portable, 11 missing.", text
        )
        self.assertIn("| F1 | WelcomeViewModelTest | test | WelcomeViewModelTests |", text)
        self.assertEqual(text.count("\n| "), len(rows) + 1)

    def test_a_cell_keeps_its_pipes_from_the_table(self) -> None:
        rows = audit(self.fixture.android, self.fixture.repo)
        rows[0].ios = "a | b"
        self.assertIn("a \\| b", table(rows))


class InputTests(AuditTestCase):
    def test_a_missing_source_set_stops_the_audit(self) -> None:
        shutil.rmtree(self.fixture.android / "app/src/androidTest")
        with self.assertRaisesRegex(InputError, "no androidTest source set"):
            audit(self.fixture.android, self.fixture.repo)

    def test_a_checkout_without_tests_stops_the_audit(self) -> None:
        for path in self.fixture.android.rglob("*.kt"):
            path.write_text("class Empty\n", encoding="utf-8")
        with self.assertRaisesRegex(InputError, "no Android test class"):
            audit(self.fixture.android, self.fixture.repo)

    def test_a_missing_parity_document_stops_the_audit(self) -> None:
        (self.fixture.repo / "docs/parity.md").unlink()
        with self.assertRaisesRegex(InputError, "cannot read"):
            audit(self.fixture.android, self.fixture.repo)

    def test_one_marker_without_the_other_stops_the_audit(self) -> None:
        rows = audit(self.fixture.android, self.fixture.repo)
        with self.assertRaisesRegex(InputError, "one audit marker"):
            updated(PARITY + f"\n{BEGIN}\n", rows)


if __name__ == "__main__":
    unittest.main()
