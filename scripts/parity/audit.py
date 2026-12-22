#!/usr/bin/env python3
"""Audits the iOS tests against the test classes of nyx-android, and writes the result into
docs/parity.md as one checklist table.

Reads, in the nyx-android checkout:
  app/src/test/**/*.kt         the unit tests
  app/src/androidTest/**/*.kt  the instrumented tests

Reads, in this repository:
  docs/parity.md                the features table, the not-portable classes and the rest
  Packages/*/Tests/**/*.swift   the iOS tests (NyxUITests is not read: the scheme skips it)

An Android test class is a Kotlin file with an `@Test` in it, named by the file, and its cases are
the names of its `@Test` functions. Its feature is the row of the features table whose "Android
tests" names it, else the one its package points to (`PACKAGE_FEATURES`). Its iOS side is, in this
order:
  - the iOS suites that port it: a suite named after it (`FooTest` -> `FooTests`), and every suite
    whose doc comment names it as a port, either in a sentence that says so (`PORT_MARKER`:
    "The port of nyx-android's `FooTest`.", "Ported from nyx-android's `FooTest`.", never "not
    ported") or with a test of its own under one of the class's case names (`@Test("<case>")`,
    `func test_<case>()`); a doc that only names the class ("which `FooTest` does not test") ports
    nothing;
  - "not portable: <reason>" for the whole class only: from the list under NOT_PORTABLE_HEADING in
    docs/parity.md (`- `FooTest`: <reason>`), from `OUT_OF_SCOPE` (calls), or from docs/parity.md's
    own words: an item whose head names only the class (with other classes, or "all three cases")
    in a list whose lead-in says "not portable" or "not ported", else a sentence naming the class
    that says so, in either case with a reason that names no case of it (`PART`: a case, a quoted
    case name, or a part that is ported);
  - "MISSING".

The table goes between BEGIN and END in docs/parity.md, which the script adds at the end of the
file the first time.

Usage:
  python3 scripts/parity/audit.py [--android PATH]           write the table
  python3 scripts/parity/audit.py --check [--android PATH]   exit 1 if the table would change
  python3 scripts/parity/audit.py --missing [--android PATH] also print each MISSING class

PATH defaults to the sibling checkout ../nyx-android. Python 3 standard library only. Exit codes:
0 up to date (or written), 1 the table would change (--check), 2 the inputs cannot be read or
hold no test class.
"""

from __future__ import annotations

import argparse
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
DEFAULT_ANDROID = REPO.parent / "nyx-android"
PARITY = Path("docs/parity.md")
SOURCE_SETS = ("test", "androidTest")
# The folders whose test suites port a class. NyxUITests is not one: the Nyx scheme skips it, so its
# tests run in no gate and port nothing.
IOS_TEST_ROOTS = ("Packages",)

BEGIN = "<!-- parity-audit:begin (scripts/parity/audit.py writes this table) -->"
END = "<!-- parity-audit:end -->"
SECTION_HEADING = "## Test audit"
NOT_PORTABLE_HEADING = "### Android test classes not portable"
MISSING = "MISSING"

# The feature rows of the features table, in their order.
FEATURES = ("F0", "F0.1", "F1", "F2", "F3", "F4", "F4.1", "F5", "F6", "F7", "F8", "F9", "F10", "L10n")
# The feature of an Android package (the path under com/nyx/nyxchat), for the classes the features
# table does not name. The first entry that matches wins: a path with a slash matches the package or
# a package under it, a word matches a folder of the package that starts with it.
PACKAGE_FEATURES = (
    ("ui/theme", "F0"),
    ("ui/components", "F0.1"),
    ("ui/welcome", "F1"),
    ("ui/pinsetup", "F1"),
    ("ui/biometrics", "F1"),
    ("ui/aboutyou", "F1"),
    ("ui/terms", "F1"),
    ("onboarding", "F1"),
    ("user", "F1"),
    ("ui/login", "F2"),
    ("ui/security", "F2"),
    ("auth", "F2"),
    ("security", "F2"),
    ("crypto", "F2"),
    ("keystore", "F2"),
    ("contact", "F3"),
    ("invite", "F3"),
    ("qr", "F3"),
    ("group", "F5"),
    ("whistle", "F6"),
    ("directory", "F6"),
    ("attachment", "F7"),
    ("camera", "F7"),
    ("push", "F8"),
    ("notification", "F8"),
    ("websocket", "F9"),
    ("navia", "F9"),
    ("network", "F9"),
    ("settings", "F10"),
    ("language", "F10"),
    ("version", "F10"),
    ("ui/share", "F4.1"),
    ("domain/share", "F4.1"),
    ("ui/chat", "F4"),
    ("chat", "F4"),
    ("conversation", "F4"),
    ("message", "F4"),
    ("search", "F4"),
    ("localization", "L10n"),
)
# The feature of a class whose package names none, by the start of its name: the first that matches
# wins.
NAME_FEATURES = (
    ("GenerateAvatar", "F1"),
    ("KeyGate", "F2"),
    ("StoredPinAttempt", "F2"),
    ("UnkeyedPinHash", "F2"),
    ("Contact", "F3"),
    ("Invite", "F3"),
    ("QrScan", "F3"),
    ("PendingInvitation", "F3"),
    ("InboxJournal", "F9"),
    ("FrameDigest", "F9"),
    ("Message", "F4"),
    ("Conversation", "F4"),
    ("Group", "F5"),
    ("Attachment", "F7"),
    ("PeerFeatures", "F7"),
    ("Navia", "F9"),
    ("MediatorDid", "F9"),
)
# The row of the classes no feature takes: the persistence, the process and the architecture.
OTHER = "Other"
# Android packages the iOS app leaves out as a whole, with the reason docs/parity.md gives.
OUT_OF_SCOPE = (("call", "calls are out of scope on iOS"),)

KOTLIN_TEST = re.compile(r"@Test\b")
SWIFT_SUITE = re.compile(
    r"^(?:@\w+(?:\([^\n]*\))?\s+)*(?:(?:public|internal|private|fileprivate|final)\s+)*"
    r"(?:struct|class|enum|actor|extension)\s+(\w+)",
    re.MULTILINE,
)
NOT_PORTED = re.compile(r"\bnot\s+port(?:able|ed)\b", re.IGNORECASE)
# The words of a doc sentence that ports the class it names: "the port of", "ports", "ported from",
# "ported", never after "not".
PORT_MARKER = re.compile(r"(?<!\bnot )\b(?:port of|ports|ported)\b", re.IGNORECASE)
# A not-portable reason that speaks of part of a class: one of its cases, a quoted case name, or a
# part ported elsewhere. "all three cases" and "every case" speak of the whole.
PART = re.compile(
    r"(?<!\ball )(?<!\bevery )(?<!\ball \w{3} )(?<!\ball \w{4} )(?<!\ball \w{5} )\bcases?\b"
    r"|\"|(?<!\bnot )\bported\b",
    re.IGNORECASE,
)
# What the head of a whole-class item holds besides class names: "and", "all three cases",
# "themselves", "instrumented".
WHOLE_HEAD = re.compile(
    r"(?:`[\w/.]+`|,|\band\b|\ball \w+ cases\b|\bthemselves\b|\binstrumented\b|\s)*"
)
# The classes an item starts with, before the words that say why ("`FooTest` and `BarTest` scan").
LEADING_CLASSES = re.compile(r"^((?:`[\w/.]+`(?:, and |, | and ))*`[\w/.]+`) ")
# A case of a Kotlin test class: the `@Test` function's name, in backticks or plain.
KOTLIN_CASE = re.compile(
    r"@Test\b(?:\([^)]*\))?\s*(?:@\w+(?:\([^)]*\))?\s*)*fun\s+(?:`([^`]+)`|(\w+))"
)
# A case of an iOS suite: a Swift Testing `@Test("<name>")`, or an XCTest `func test_<name>()`.
SWIFT_CASE = re.compile(r'@Test\(\s*"((?:[^"\\]|\\.)*)"|\bfunc\s+test_(\w+)\s*\(')


class InputError(Exception):
    """An input that cannot be read, or holds nothing to audit."""


@dataclass(frozen=True)
class AndroidTest:
    name: str
    source_set: str
    package: str
    cases: frozenset[str] = frozenset()


@dataclass(frozen=True)
class IosSuite:
    name: str
    doc: str
    cases: frozenset[str] = frozenset()


@dataclass
class Row:
    feature: str
    test: AndroidTest
    ios: str


@dataclass
class IosTests:
    suites: list[IosSuite] = field(default_factory=list)

    def porting(self, name: str, cases: frozenset[str] = frozenset()) -> list[str]:
        """The suites that port the Android class `name`, whose cases are `cases`: named after it,
        or naming it in their doc comment in a sentence that says they port it, or with a test
        under one of its case names."""
        named = {name + "s", name + "Tests"} if name.endswith("Test") else {name + "Tests"}
        mention = re.compile(r"(?<![\w`])`?" + re.escape(name) + r"`?(?![\w])")
        return sorted(
            {
                suite.name
                for suite in self.suites
                if suite.name in named
                or (
                    mention.search(suite.doc)
                    and (
                        any(
                            mention.search(sentence) and PORT_MARKER.search(sentence)
                            for sentence in sentences(suite.doc)
                        )
                        or bool(cases & suite.cases)
                    )
                )
            }
        )


def sentences(text: str) -> list[str]:
    """`text` cut into its sentences, at every full stop or semicolon before a space, so a sentence
    that ports one class never lends its words to the next ("... `FooTest`. nyx-android's `Bar`
    wrote ...")."""
    return re.split(r"(?<=[.;])\s+", text)


def read_text(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as error:
        raise InputError(f"cannot read {path}: {error}") from error


def android_tests(android: Path) -> list[AndroidTest]:
    """The test classes of `android`'s unit and instrumented tests, one per Kotlin file with a
    test in it."""
    tests = []
    for source_set in SOURCE_SETS:
        root = android / "app" / "src" / source_set
        if not root.is_dir():
            raise InputError(f"no {source_set} source set in {android}")
        for path in sorted(root.rglob("*.kt")):
            source = read_text(path)
            if not KOTLIN_TEST.search(source):
                continue
            parts = path.relative_to(root).parent.parts
            package = "/".join(parts[parts.index("nyxchat") + 1 :] if "nyxchat" in parts else parts)
            cases = frozenset(plain or quoted for quoted, plain in KOTLIN_CASE.findall(source))
            tests.append(AndroidTest(path.stem, source_set, package, cases))
    if not tests:
        raise InputError(f"no Android test class in {android}")
    return tests


def ios_suites(repo: Path) -> IosTests:
    """The suites of the iOS tests, each with the doc comment above its declaration."""
    found = IosTests()
    for root_name in IOS_TEST_ROOTS:
        root = repo / root_name
        if not root.is_dir():
            raise InputError(f"no {root_name} in {repo}")
        for path in sorted(root.rglob("*.swift")):
            folders = path.relative_to(repo).parts[:-1]
            if any(folder in ("Vendor", ".build") for folder in folders):
                continue
            if any(folder.endswith("Tests") for folder in folders):
                found.suites.extend(suites_in(read_text(path)))
    if not found.suites:
        raise InputError(f"no iOS test suite in {repo}")
    return found


def suites_in(source: str) -> list[IosSuite]:
    """The top-level declarations of `source`, each with its doc comment and the names of the
    tests between it and the next top-level declaration."""
    suites = []
    lines = source.split("\n")
    matches = list(SWIFT_SUITE.finditer(source))
    for position, match in enumerate(matches):
        line = source.count("\n", 0, match.start())
        doc = []
        index = line - 1
        while index >= 0 and lines[index].startswith("///"):
            doc.insert(0, lines[index][3:].strip())
            index -= 1
        end = matches[position + 1].start() if position + 1 < len(matches) else len(source)
        cases = frozenset(
            re.sub(r"\\(.)", r"\1", quoted) if quoted else method
            for quoted, method in SWIFT_CASE.findall(source, match.end(), end)
        )
        suites.append(IosSuite(match.group(1), " ".join(doc), cases))
    return suites


def features_by_class(parity: str) -> dict[str, str]:
    """The feature row of each class the features table names in its "Android tests" column."""
    features: dict[str, str] = {}
    section = parity.split("\n## Features", 1)[-1].split("\n## ", 1)[0]
    for line in section.split("\n"):
        cells = [cell.strip() for cell in line.strip().strip("|").split("|")]
        if len(cells) < 6 or cells[0] not in FEATURES:
            continue
        for name in re.findall(r"\b([A-Z]\w*Test)\b", cells[4]):
            features.setdefault(name, cells[0])
    return features


def not_portable_list(parity: str) -> dict[str, str]:
    """The classes of the list under NOT_PORTABLE_HEADING, with their reasons, an item's
    indented lines joined to it."""
    if NOT_PORTABLE_HEADING not in parity:
        return {}
    section = parity.split(NOT_PORTABLE_HEADING, 1)[1].split("\n#", 1)[0]
    joined = re.sub(r"\n {2,}", " ", section)
    return {
        match.group(1): match.group(2).strip()
        for match in re.finditer(r"^- `(\w+)`: (.+)$", joined, re.MULTILINE)
    }


def not_ported_reason(parity: str, name: str) -> str | None:
    """Why `parity`, outside the audit's own table, says the whole class `name` is not portable or
    not ported: the item whose head names only it and other classes (`- `FooTest`: <reason>`) in a
    list whose lead-in says so, else the first sentence that names it and says so, in either case
    with a reason that speaks of no part of it (`PART`). An item or sentence about one case of a
    class (`- `FooTest`'s `case`: ...`, "its isolated process case") leaves the class to its
    ports."""
    text = parity.split(BEGIN, 1)[0] + parity.split(END, 1)[-1] if BEGIN in parity else parity
    mention = re.compile(r"`" + re.escape(name) + r"`(?!'s)")
    prose: list[str] = []
    lead_in_says_so = False
    for block in re.split(r"\n\s*\n", text):
        items = re.split(r"\n(?=- )", block)
        if not block.startswith("- "):
            lead = items.pop(0)
            flat = " ".join(line.strip() for line in lead.split("\n"))
            prose += re.split(r"(?<=[.;])\s+(?=[A-Z`])", flat)
            lead_in_says_so = flat.endswith(":") and bool(NOT_PORTED.search(flat))
        for item in items:
            flat = " ".join(line.strip() for line in item[2:].split("\n"))
            head, colon, reason = flat.partition(": ")
            if not colon or not WHOLE_HEAD.fullmatch(head):
                # An item with no head of its own: the classes it starts with, and the whole item
                # as the reason ("- `FooTest` and `BarTest` scan the imports; ...").
                leading = LEADING_CLASSES.match(flat)
                head, reason = (leading.group(1), flat) if leading else ("", "")
            if (
                lead_in_says_so
                and mention.search(head)
                and not PART.search(first_sentence(reason))
            ):
                return first_sentence(reason)
    for sentence in prose:
        if (
            mention.search(sentence)
            and NOT_PORTED.search(sentence)
            and not PART.search(NOT_PORTED.sub("", sentence))
        ):
            return first_sentence(sentence)
    return None


def first_sentence(text: str) -> str:
    return re.split(r"(?<=\.)\s+(?=[A-Z`])", text.strip(), maxsplit=1)[0].rstrip(".")


def feature_of(test: AndroidTest, named: dict[str, str]) -> str:
    """The feature row that names `test`, else the one of its package, else the one of its name,
    else OTHER."""
    if test.name in named:
        return named[test.name]
    folders = test.package.split("/")
    for segment, feature in PACKAGE_FEATURES:
        if "/" in segment:
            if test.package == segment or test.package.startswith(segment + "/"):
                return feature
        elif any(folder.startswith(segment) for folder in folders):
            return feature
    for start, feature in NAME_FEATURES:
        if test.name.startswith(start):
            return feature
    return OTHER


def ios_side(test: AndroidTest, ios: IosTests, parity: str, listed: dict[str, str]) -> str:
    suites = ios.porting(test.name, test.cases)
    if suites:
        return ", ".join(suites)
    if test.name in listed:
        return f"not portable: {listed[test.name]}"
    for folder, reason in OUT_OF_SCOPE:
        if folder in test.package.split("/"):
            return f"not portable: {reason}"
    reason = not_ported_reason(parity, test.name)
    if reason:
        return f"not portable: {reason}"
    return MISSING


def audit(android: Path, repo: Path) -> list[Row]:
    parity = read_text(repo / PARITY)
    ios = ios_suites(repo)
    named = features_by_class(parity)
    listed = not_portable_list(parity)
    rows = [
        Row(feature_of(test, named), test, ios_side(test, ios, parity, listed))
        for test in android_tests(android)
    ]
    order = {feature: index for index, feature in enumerate(FEATURES + (OTHER,))}
    rows.sort(key=lambda row: (order[row.feature], row.test.name, row.test.source_set))
    return rows


def cell(text: str) -> str:
    return text.replace("|", "\\|").replace("\n", " ")


def table(rows: list[Row]) -> str:
    ported = sum(1 for row in rows if row.ios != MISSING and not row.ios.startswith("not portable"))
    portable = sum(1 for row in rows if row.ios.startswith("not portable"))
    missing = sum(1 for row in rows if row.ios == MISSING)
    lines = [
        BEGIN,
        "",
        f"{len(rows)} Android test classes: {ported} ported, {portable} not portable, "
        f"{missing} missing.",
        "",
        "| Feature | Android test class | Source set | iOS |",
        "|---|---|---|---|",
    ]
    lines += [
        f"| {row.feature} | {row.test.name} | {row.test.source_set} | {cell(row.ios)} |"
        for row in rows
    ]
    lines += ["", END]
    return "\n".join(lines)


def updated(parity: str, rows: list[Row]) -> str:
    """`parity` with the audit table in place of the one between BEGIN and END, or with a new
    section at its end."""
    new = table(rows)
    if BEGIN in parity and END in parity:
        before = parity.split(BEGIN, 1)[0]
        after = parity.split(END, 1)[1]
        return before + new + after
    if BEGIN in parity or END in parity:
        raise InputError(f"{PARITY} has one audit marker without the other")
    return parity.rstrip("\n") + f"\n\n{SECTION_HEADING}\n\n{new}\n"


def main() -> int:
    parser = argparse.ArgumentParser(description="Audit the iOS tests against nyx-android's.")
    parser.add_argument(
        "--android", type=Path, default=DEFAULT_ANDROID, help="the nyx-android checkout"
    )
    parser.add_argument("--check", action="store_true", help="exit 1 if the table would change")
    parser.add_argument("--missing", action="store_true", help="print each MISSING class")
    arguments = parser.parse_args()

    try:
        rows = audit(arguments.android.resolve(), REPO)
        parity = read_text(REPO / PARITY)
        content = updated(parity, rows)
    except InputError as error:
        print(f"audit: {error}", file=sys.stderr)
        return 2

    if arguments.missing:
        for row in rows:
            if row.ios == MISSING:
                print(f"audit: missing: {row.feature} {row.test.name} ({row.test.source_set})")
    if content == parity:
        print("audit: up to date")
        return 0
    if arguments.check:
        print(f"audit: out of date: {PARITY}", file=sys.stderr)
        print("audit: run python3 scripts/parity/audit.py to update", file=sys.stderr)
        return 1
    (REPO / PARITY).write_text(content, encoding="utf-8")
    print(f"audit: wrote {PARITY}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
