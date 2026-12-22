#!/usr/bin/env python3
"""Generates the design tokens of NyxDesignSystem from the theme of nyx-android.

Reads, in the nyx-android checkout:
  app/src/main/java/com/nyx/nyxchat/ui/theme/Color.kt       colours
  app/src/main/java/com/nyx/nyxchat/ui/theme/NyxColors.kt   the dark and the light palette
  app/src/main/java/com/nyx/nyxchat/ui/theme/Dimensions.kt  dimensions
  app/src/main/java/com/nyx/nyxchat/ui/theme/Type.kt        font families and text styles
  app/src/main/java/com/nyx/nyxchat/ui/theme/Theme.kt       the Material 3 dark and light colour schemes
  app/src/main/res/font/*.ttf                                the fonts

Writes, in this repository:
  Packages/NyxKit/Sources/NyxDesignSystem/Tokens/{NyxColors,NyxPalette,NyxDimensions,
    NyxTypography,NyxColorScheme}.swift
  Packages/NyxKit/Sources/NyxDesignSystem/Resources/Fonts/*.ttf (byte-identical copies)
  Packages/NyxKit/Tests/NyxDesignSystemTests/Resources/android-tokens.json (the manifest that
    TokenParityTests checks the Swift tokens against)

Token names stay the Android names, in lowerCamelCase. Colours keep their ARGB value, dimensions
are points (one point per dp) and text sizes are points (one point per sp). The output depends only
on the inputs, in their declaration order, so a second run writes the same bytes.

Dimensions.kt stays the source of every dimension, with two exceptions that are written down in
this file, each with its reason: IOS_DIMENSION_OVERRIDES holds the values iOS deliberately keeps
other than Android's, and IOS_ONLY_DIMENSIONS the dimensions Android has no token for. Both end up
in the Swift file under a comment and in the manifest with their reason. Type.kt is the source of
every text size the same way, with IOS_TEXT_SIZE_OVERRIDES and IOS_TEXT_STYLE_OVERRIDES holding the
sizes iOS raises to the Human Interface Guidelines scale (line heights scale with them).

Every dimension and every text size, line height and letter spacing is written as `.ui(value)`,
which multiplies it by `NyxUIScale.factor`, the one knob for the size of the whole iOS interface.
The manifest keeps the values before the factor. IOS_UNSCALED_DIMENSIONS names the hairlines that
keep their width.

Usage:
  python3 scripts/tokens/gen_tokens.py [--android PATH]          write the outputs
  python3 scripts/tokens/gen_tokens.py --check [--android PATH]  exit 1 if an output would change

PATH defaults to the sibling checkout ../nyx-android. Python 3 standard library only. Exit codes:
0 up to date (or written), 1 an output would change (--check), 2 the inputs cannot be read or
contain a declaration the script does not understand.
"""

from __future__ import annotations

import argparse
import json
import math
import re
import struct
import sys
import textwrap
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
DEFAULT_ANDROID = REPO.parent / "nyx-android"

THEME = "app/src/main/java/com/nyx/nyxchat/ui/theme"
COLOR_KT = f"{THEME}/Color.kt"
NYX_COLORS_KT = f"{THEME}/NyxColors.kt"
DIMENSIONS_KT = f"{THEME}/Dimensions.kt"
TYPE_KT = f"{THEME}/Type.kt"
THEME_KT = f"{THEME}/Theme.kt"
FONT_DIR = "app/src/main/res/font"

DESIGN_SYSTEM = "Packages/NyxKit/Sources/NyxDesignSystem"
TOKENS = f"{DESIGN_SYSTEM}/Tokens"
FONTS = f"{DESIGN_SYSTEM}/Resources/Fonts"
MANIFEST = "Packages/NyxKit/Tests/NyxDesignSystemTests/Resources/android-tokens.json"

# The slots of `ColorScheme(` in the order Theme.kt passes them; it sets every one.
SCHEME_SLOTS = [
    "primary",
    "onPrimary",
    "primaryContainer",
    "onPrimaryContainer",
    "inversePrimary",
    "secondary",
    "onSecondary",
    "secondaryContainer",
    "onSecondaryContainer",
    "tertiary",
    "onTertiary",
    "tertiaryContainer",
    "onTertiaryContainer",
    "background",
    "onBackground",
    "surface",
    "onSurface",
    "surfaceVariant",
    "onSurfaceVariant",
    "surfaceTint",
    "inverseSurface",
    "inverseOnSurface",
    "error",
    "onError",
    "errorContainer",
    "onErrorContainer",
    "outline",
    "outlineVariant",
    "scrim",
    "surfaceBright",
    "surfaceDim",
    "surfaceContainerLowest",
    "surfaceContainerLow",
    "surfaceContainer",
    "surfaceContainerHigh",
    "surfaceContainerHighest",
]

# Compose's FontWeight constants.
FONT_WEIGHTS = {
    "Thin": 100,
    "ExtraLight": 200,
    "Light": 300,
    "Normal": 400,
    "Medium": 500,
    "SemiBold": 600,
    "Bold": 700,
    "ExtraBold": 800,
    "Black": 900,
}
FONT_WEIGHTS.update({f"W{w}": w for w in range(100, 1000, 100)})

# The Swift NyxFontWeight constant of each weight.
SWIFT_WEIGHTS = {
    100: "thin",
    200: "extraLight",
    300: "light",
    400: "normal",
    500: "medium",
    600: "semiBold",
    700: "bold",
    800: "extraBold",
    900: "black",
}

# The two palettes of NyxColors.kt, by the key their colour scheme and their Swift value take.
PALETTES = {"dark": "NyxDarkColors", "light": "NyxLightColors"}

SYSTEM_FAMILY = "FontFamily.Default"
LINE_LENGTH = 100  # .swift-format
TEXT_STYLE_ARGUMENTS = ["fontFamily", "fontWeight", "fontSize", "lineHeight", "letterSpacing"]


class InputError(Exception):
    """An input that is missing or holds a declaration the script does not understand."""


# Kotlin parsing


def read(android: Path, path: str) -> str:
    try:
        return (android / path).read_text(encoding="utf-8")
    except OSError as error:
        raise InputError(f"cannot read {path} in {android}: {error.strerror}") from None


def swift_name(android_name: str) -> str:
    if not re.fullmatch(r"[A-Za-z][A-Za-z0-9]*", android_name):
        raise InputError(f"{android_name!r} is not a plain identifier")
    return android_name[0].lower() + android_name[1:]


def number(literal: str) -> int | float:
    value = float(literal)
    return int(value) if value.is_integer() else value


def swift_number(value: int | float) -> str:
    return str(value)


def ui_number(value: int | float) -> str:
    """`value` times `NyxUIScale.factor`; zero stays a plain zero."""
    return "0" if value == 0 else f".ui({swift_number(value)})"


def check_unique(names: list[str], what: str) -> None:
    seen = set()
    for name in names:
        if name in seen:
            raise InputError(f"{what} {name} is declared twice")
        seen.add(name)


def declarations(text: str, path: str, value_pattern: str, body_start: str | None = None):
    """The `val name = value` lines of a Kotlin file with the comments and blank lines between them.

    Yields ("comment", text), ("blank", None) and ("token", (name, match, trailing comment)). Lines
    before `body_start` (or the package and import lines), block comments and the closing brace are
    skipped; any other line stops the script, so a declaration in a new form is never dropped.
    """
    lines = text.splitlines()
    index = 0
    if body_start is not None:
        while index < len(lines) and not lines[index].startswith(body_start):
            index += 1
        if index == len(lines):
            raise InputError(f"{path}: no line starts with {body_start!r}")
        index += 1
    in_block_comment = False
    value = re.compile(rf"val (\w+) = {value_pattern}(?:\s*//\s*(.*))?")
    for line_number, raw in enumerate(lines[index:], start=index + 1):
        line = raw.strip()
        if in_block_comment:
            in_block_comment = "*/" not in line
            continue
        if line.startswith("/*"):
            in_block_comment = "*/" not in line
            continue
        if not line:
            yield "blank", None
        elif line.startswith("//"):
            yield "comment", line[2:].strip()
        elif line.startswith(("package ", "import ")) or line == "}":
            continue
        else:
            match = value.fullmatch(line)
            if match is None:
                raise InputError(f"{path}:{line_number}: unrecognised declaration: {line}")
            yield "token", (match.group(1), match, match.group(match.re.groups))


# The named colours of Compose that Color.kt may use in place of a hex literal
NAMED_COLORS = {"Black": 0xFF000000, "White": 0xFFFFFFFF}


def parse_colors(android: Path) -> list[dict]:
    items = []
    for kind, payload in declarations(
        read(android, COLOR_KT), COLOR_KT, r"(?:Color\(0x([0-9A-Fa-f]{8})\)|Color\.(Black|White))"
    ):
        if kind == "token":
            name, match, trailing = payload
            argb = int(match.group(2), 16) if match.group(2) else NAMED_COLORS[match.group(3)]
            items.append({"kind": kind, "name": name, "argb": argb, "trailing": trailing})
        else:
            items.append({"kind": kind, "text": payload})
    tokens = [item for item in items if item["kind"] == "token"]
    if not tokens:
        raise InputError(f"{COLOR_KT}: no colours")
    check_unique([item["name"] for item in tokens], "colour")
    return items


# Palettes


def closing_parenthesis(text: str, opening: int) -> int:
    """The index of the `)` that closes the `(` at `opening`."""
    depth = 0
    for index in range(opening, len(text)):
        if text[index] == "(":
            depth += 1
        elif text[index] == ")":
            depth -= 1
            if depth == 0:
                return index
    raise InputError(f"{NYX_COLORS_KT}: the parenthesis at offset {opening} is never closed")


def split_arguments(text: str) -> list[str]:
    """`text` cut at the commas that are not inside a call."""
    parts, depth, start = [], 0, 0
    for index, char in enumerate(text):
        if char == "(":
            depth += 1
        elif char == ")":
            depth -= 1
        elif char == "," and depth == 0:
            parts.append(text[start:index])
            start = index + 1
    parts.append(text[start:])
    return [part.strip() for part in parts if part.strip()]


def float32(value: float) -> float:
    return struct.unpack("f", struct.pack("f", value))[0]


def with_alpha(argb: int, alpha: float) -> int:
    """`argb` with the alpha of Compose's `Color.copy(alpha =)`: `alpha * 255 + 0.5` in Float."""
    if not 0 <= alpha <= 1:
        raise InputError(f"{NYX_COLORS_KT}: the alpha {alpha} is not between 0 and 1")
    channel = int(float32(float32(float32(alpha) * 255) + 0.5))
    return (channel << 24) | (argb & 0x00FFFFFF)


def evaluate(expression: str, names: dict):
    """A palette value: a colour literal or `Color.Transparent`, the `copy(alpha =)` of a colour,
    a `private val` or `internal val` above, `true` or `false`, or a `listOf` of colours."""
    expression = expression.strip()
    if expression == "Color.Transparent":
        return 0
    if match := re.fullmatch(r"Color\(0x([0-9A-Fa-f]{8})\)", expression):
        return int(match.group(1), 16)
    if match := re.fullmatch(r"(.+)\.copy\(alpha = (\d+(?:\.\d+)?)f\)", expression, re.S):
        base = evaluate(match.group(1), names)
        if not is_colour(base):
            raise InputError(f"{NYX_COLORS_KT}: {expression!r} is not the copy of one colour")
        return with_alpha(base, float(match.group(2)))
    if match := re.fullmatch(r"listOf\((.*)\)", expression, re.S):
        return [evaluate(item, names) for item in split_arguments(match.group(1))]
    if expression in ("true", "false"):
        return expression == "true"
    if expression in names:
        return names[expression]
    raise InputError(f"{NYX_COLORS_KT}: cannot read the value {expression!r}")


def is_colour(value) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


# The Kotlin types a field of NyxColors may have, with the check of a value of each.
PALETTE_TYPES = {
    "Boolean": lambda value: isinstance(value, bool),
    "Color": is_colour,
    "List<Color>": lambda value: isinstance(value, list) and all(map(is_colour, value)),
}


def parse_palette_fields(text: str) -> list[dict]:
    """The fields of `class NyxColors(...)` in order, each with its KDoc."""
    start = text.find("class NyxColors(")
    if start < 0:
        raise InputError(f"{NYX_COLORS_KT}: no `class NyxColors(`")
    opening = start + len("class NyxColors")
    body = text[opening + 1 : closing_parenthesis(text, opening)]
    field = re.compile(
        r"(?:/\*\*(?P<doc>.*?)\*/\s*)?val (?P<name>\w+): (?P<type>[\w<>]+),\s*", re.S
    )
    fields, end = [], 0
    for match in field.finditer(body):
        if body[end : match.start()].strip():
            raise InputError(f"{NYX_COLORS_KT}: unrecognised text in NyxColors")
        end = match.end()
        name, kind = match.group("name"), match.group("type")
        if kind not in PALETTE_TYPES:
            raise InputError(f"{NYX_COLORS_KT}: {name} has the type {kind}")
        doc = [
            re.sub(r"\[(\w+)\]", r"`\1`", re.sub(r"^\s*\*?\s?", "", line).rstrip())
            for line in (match.group("doc") or "").strip().splitlines()
        ]
        fields.append({"name": name, "type": kind, "doc": [line for line in doc if line]})
    if body[end:].strip():
        raise InputError(f"{NYX_COLORS_KT}: unrecognised text in NyxColors")
    check_unique([field["name"] for field in fields], "palette field")
    return fields


def parse_palettes(android: Path) -> tuple[list[dict], dict[str, dict]]:
    """The fields of the palette and the values `NyxDarkColors` and `NyxLightColors` give them."""
    text = read(android, NYX_COLORS_KT)
    fields = parse_palette_fields(text)
    names = parse_named_values(text)
    palettes = {}
    for key, name in PALETTES.items():
        declaration = re.search(rf"^val {name} = NyxColors\(", text, re.M)
        if declaration is None:
            raise InputError(f"{NYX_COLORS_KT}: no `val {name} = NyxColors(`")
        opening = declaration.end() - 1
        values: dict = {}
        for argument in split_arguments(text[opening + 1 : closing_parenthesis(text, opening)]):
            pair = re.fullmatch(r"(\w+) = (.+)", argument, re.S)
            if pair is None or pair.group(1) in values:
                raise InputError(f"{NYX_COLORS_KT}: {name}: unrecognised argument {argument!r}")
            values[pair.group(1)] = evaluate(pair.group(2), names)
        known = {field["name"] for field in fields}
        if values.keys() != known:
            difference = ", ".join(sorted(values.keys() ^ known))
            raise InputError(f"{NYX_COLORS_KT}: {name} and NyxColors differ in {difference}")
        for field in fields:
            if not PALETTE_TYPES[field["type"]](values[field["name"]]):
                raise InputError(f"{NYX_COLORS_KT}: {name}.{field['name']} is not a {field['type']}")
        palettes[key] = {field["name"]: values[field["name"]] for field in fields}
    return fields, palettes


# Where iOS deliberately differs from Dimensions.kt. Android stays the source of every dimension
# that is not named here; a value here replaces Android's in the generated tokens and says why in
# the Swift file and the manifest. A name must exist in Dimensions.kt with another value, so an
# override that Android has caught up with, or one for a token Android dropped, fails the script.
IOS_DIMENSION_OVERRIDES = {
    "reactionChipHitHeight": (
        44,
        "iOS keeps the 44 point touch target of the Human Interface Guidelines, Android 48 dp.",
    ),
    "messageRunGap": (
        8,
        "iOS adds it to messageRowSpacing (4), which makes the 12 between two runs that Android "
        "has in this one token.",
    ),
}

# Dimensions only iOS has, in the order they are written after the Android ones: (name, points,
# why Android has no such token). A name that Dimensions.kt gains later fails the script, so the
# entry goes and the Android token takes over.
IOS_ONLY_DIMENSIONS = [
    ("reactionChipInset", 8, "Android names the same inset reactionStripInset since the e2e pass."),
    ("reactionChipEmojiSize", 12, "Android sizes the emoji of a chip in its own composable."),
    (
        "messageJoinedCornerRadius",
        4,
        "The corner of a bubble that joins its neighbour in a run, which Android draws in place.",
    ),
    (
        "composerControlSize",
        48,
        "The composer's field pill is at least this tall and its round Send and mic buttons, "
        "glass ring included, are this wide, so the three line up; Android sizes them in place.",
    ),
    ("selectionIndicatorSize", 22, "The selection checkbox of the group member picker."),
    ("selectionCheckSize", 14, "The check inside that checkbox."),
    (
        "settingsSectionSpacing",
        28,
        "The gap between two settings sections (Profile, Security, Language, About).",
    ),
    (
        "settingsInlineFieldCornerRadius",
        12,
        "The text field of the inline display-name edit.",
    ),
    (
        "whistleMessageFieldMinHeight",
        160,
        "The multiline first-message field of the start-a-whistle screen, tall enough to read as "
        "'write what happened' and not as a search box.",
    ),
    (
        "torBridgeFieldMinHeight",
        120,
        "The multiline field for pasted bridge lines on the Tor settings screen, a few lines "
        "high and wide enough for a line to wrap.",
    ),
]


# Dimensions written as they are, without `NyxUIScale.factor`: hairline borders, which stay one or
# a few points thin whatever the size of the interface.
IOS_UNSCALED_DIMENSIONS = {"borderWidthThin", "borderWidthMedium", "borderWidthThick"}


def with_ios_dimensions(items: list[dict]) -> list[dict]:
    """`items` with the iOS overrides applied and the iOS-only dimensions after them."""
    tokens = {item["name"]: item for item in items if item["kind"] == "token"}
    result = []
    for item in items:
        if item["kind"] == "token" and item["name"] in IOS_DIMENSION_OVERRIDES:
            points, reason = IOS_DIMENSION_OVERRIDES[item["name"]]
            if points == item["dp"]:
                raise InputError(f"{DIMENSIONS_KT}: {item['name']} is {points} on both platforms")
            item = {**item, "dp": points, "androidDp": item["dp"], "reason": reason}
        result.append(item)
    for name in IOS_DIMENSION_OVERRIDES:
        if name not in tokens:
            raise InputError(f"{DIMENSIONS_KT}: no {name}, which IOS_DIMENSION_OVERRIDES overrides")
    result.append({"kind": "blank"})
    result.append({"kind": "comment", "text": "Only on iOS: Dimensions.kt has no token of these names."})
    for name, points, reason in IOS_ONLY_DIMENSIONS:
        if name in tokens:
            raise InputError(f"{DIMENSIONS_KT}: has {name}, which IOS_ONLY_DIMENSIONS lists")
        result.append({"kind": "comment", "text": reason})
        result.append(
            {"kind": "token", "name": name, "dp": points, "trailing": "", "reason": reason, "iosOnly": True}
        )
    names = [item["name"] for item in result if item["kind"] == "token"]
    check_unique(names, "dimension")
    for name in IOS_UNSCALED_DIMENSIONS:
        if name not in names:
            raise InputError(f"{DIMENSIONS_KT}: no {name}, which IOS_UNSCALED_DIMENSIONS names")
    return [
        {**item, "unscaled": True}
        if item["kind"] == "token" and item["name"] in IOS_UNSCALED_DIMENSIONS
        else item
        for item in result
    ]


def parse_dimensions(android: Path) -> list[dict]:
    items = []
    text = read(android, DIMENSIONS_KT)
    for kind, payload in declarations(
        text, DIMENSIONS_KT, r"(\d+(?:\.\d+)?)\.dp", body_start="object Dimensions {"
    ):
        if kind == "token":
            name, match, trailing = payload
            items.append(
                {"kind": kind, "name": name, "dp": number(match.group(2)), "trailing": trailing}
            )
        else:
            items.append({"kind": kind, "text": payload})
    tokens = [item for item in items if item["kind"] == "token"]
    if not tokens:
        raise InputError(f"{DIMENSIONS_KT}: no dimensions")
    check_unique([token["name"] for token in tokens], "dimension")
    return items


def preceding_comment(text: str, start: int) -> list[str]:
    """The `//` lines or the KDoc block directly above the line that starts at `start`."""
    lines = text[:start].splitlines()
    comment: list[str] = []
    if lines and lines[-1].strip().endswith("*/"):
        while lines:
            line = lines.pop().strip()
            comment.insert(0, line)
            if line.startswith("/**"):
                break
        body = []
        for line in comment:
            line = re.sub(r"^/\*\*|\*/$", "", line).strip()
            line = re.sub(r"^\* ?", "", line).rstrip()
            body.append(line)
        while body and not body[0]:
            body.pop(0)
        while body and not body[-1]:
            body.pop()
        return body
    while lines and lines[-1].strip().startswith("//"):
        comment.insert(0, lines.pop().strip()[2:].strip())
    return comment


TEXT_STYLE = r"TextStyle\(((?:[^()]|\([^()]*\))*)\)"


def parse_text_style(arguments: str, name: str, families: dict, sizes: dict) -> dict:
    values = {}
    for argument in (part.strip() for part in re.split(r",(?![^()]*\))", arguments)):
        if not argument:
            continue
        match = re.fullmatch(r"(\w+)\s*=\s*(.+)", argument, re.S)
        if match is None or match.group(1) not in TEXT_STYLE_ARGUMENTS:
            raise InputError(f"{TYPE_KT}: {name}: unrecognised argument {argument!r}")
        values[match.group(1)] = re.sub(r"\s+", "", match.group(2))
    missing = [key for key in TEXT_STYLE_ARGUMENTS if key not in values]
    if missing:
        raise InputError(f"{TYPE_KT}: {name}: missing {', '.join(missing)}")

    family = values["fontFamily"]
    if family != SYSTEM_FAMILY and family not in families:
        raise InputError(f"{TYPE_KT}: {name}: unknown font family {family}")
    weight = re.fullmatch(r"FontWeight\.(\w+)", values["fontWeight"])
    if weight is None or weight.group(1) not in FONT_WEIGHTS:
        raise InputError(f"{TYPE_KT}: {name}: unknown font weight {values['fontWeight']}")
    style = {"name": name, "fontFamily": family, "fontWeight": FONT_WEIGHTS[weight.group(1)]}
    for key in ("fontSize", "lineHeight", "letterSpacing"):
        sp = re.fullmatch(r"\(?(-?\d+(?:\.\d+)?)\)?\.sp", values[key])
        if sp is not None:
            style[key] = number(sp.group(1))
        elif values[key] in sizes:
            style[key] = sizes[values[key]]["sp"]
            style[f"{key}Constant"] = values[key]
        else:
            raise InputError(f"{TYPE_KT}: {name}: {key} {values[key]} is not in sp")
    return style


# The one form of a face the script reads: a font resource and a weight, by position.
FONT_FACE = re.compile(r"Font\(\s*R\.font\.(\w+)\s*,\s*FontWeight\.(\w+)\s*,?\s*\)")


# A text size declared on its own, which the styles of the same file read by name.
TEXT_SIZE = re.compile(r"^val (\w+) = (\d+(?:\.\d+)?)\.sp[ \t]*(?://.*)?$", re.M)


def parse_typography(android: Path, fonts: dict) -> tuple[list[dict], list[dict], list[dict]]:
    text = read(android, TYPE_KT)

    sizes = {}
    for match in TEXT_SIZE.finditer(text):
        sizes[match.group(1)] = {
            "name": match.group(1),
            "sp": number(match.group(2)),
            "comment": preceding_comment(text, match.start()),
        }

    families = {}
    family_pattern = re.compile(r"val (\w+) =\s*FontFamily\(((?:\s*Font\([^()]*\),?)+)\s*\)")
    for match in family_pattern.finditer(text):
        faces = []
        for entry in re.findall(r"Font\([^()]*\)", match.group(2)):
            face = FONT_FACE.fullmatch(entry)
            if face is None:
                raise InputError(
                    f"{TYPE_KT}: {match.group(1)}: {' '.join(entry.split())} is not in the form "
                    "Font(R.font.x, FontWeight.Y)"
                )
            file, weight = face.group(1), face.group(2)
            if weight not in FONT_WEIGHTS:
                raise InputError(f"{TYPE_KT}: {match.group(1)}: unknown font weight {weight}")
            if file not in fonts:
                raise InputError(f"{TYPE_KT}: {match.group(1)}: {file} is not in {FONT_DIR}")
            if fonts[file]["weight"] != FONT_WEIGHTS[weight]:
                raise InputError(
                    f"{TYPE_KT}: {match.group(1)} declares {file} as {weight}, "
                    f"its OS/2 weight is {fonts[file]['weight']}"
                )
            faces.append({"weight": FONT_WEIGHTS[weight], "font": file})
        families[match.group(1)] = faces
    if len(families) != len(re.findall(r"FontFamily\(", text)):
        raise InputError(
            f"{TYPE_KT}: a FontFamily( declaration is not in the form Font(R.font.x, FontWeight.Y)"
        )
    check_unique(list(families), "font family")

    styles = []
    block = re.search(r"val Typography =\s*Typography\(", text)
    if block is None:
        raise InputError(f"{TYPE_KT}: no `val Typography = Typography(`")
    slot_pattern = re.compile(rf"(\w+) =\s*{TEXT_STYLE},?")
    position = block.end()
    while True:
        match = slot_pattern.match(
            text, re.match(r"\s*(?://[^\n]*\n\s*)*", text[position:]).end() + position
        )
        if match is None:
            break
        style = parse_text_style(match.group(2), match.group(1), families, sizes)
        style["comment"] = preceding_comment(text, text.rfind("\n", 0, match.start()) + 1)
        styles.append(style)
        position = match.end()
    if not re.match(r"\s*\)", text[position:]):
        raise InputError(f"{TYPE_KT}: an entry of Typography( is not `slot = TextStyle(...)`")

    for match in re.finditer(rf"^val (\w+) =\s*{TEXT_STYLE}", text, re.M):
        style = parse_text_style(match.group(2), match.group(1), families, sizes)
        style["comment"] = preceding_comment(text, match.start())
        styles.append(style)
    if len(styles) != len(re.findall(r"TextStyle\(", text)):
        raise InputError(
            f"{TYPE_KT}: a TextStyle( is neither a Typography slot nor a top-level val"
        )
    check_unique([style["name"] for style in styles], "text style")
    if len(sizes) != len(re.findall(r"^val \w+ = [^\n]*\.sp\b", text, re.M)):
        raise InputError(f"{TYPE_KT}: a text size is not in the form `val Name = 14.5.sp`")

    family_list = [{"name": name, "faces": faces} for name, faces in families.items()]
    family_list.append({"name": SYSTEM_FAMILY, "faces": []})
    return family_list, styles, list(sizes.values())

# Where iOS sets text larger than Type.kt: Android's sp read about 14% smaller on an iPhone, and
# Apple's body text is 17 pt. A text size declared on its own, in points.
IOS_TEXT_SIZE_OVERRIDES = {
    "ChatTextSize": (
        17,
        "iOS sets the chat text at 17 pt, the Human Interface Guidelines body size, Android 14.5 sp.",
    ),
}

# The Material slots whose size iOS raises, in points. A style that reads a size above takes its
# size from there; every line height listed here or following a size scales with the size and
# rounds to a whole point.
IOS_TEXT_STYLE_OVERRIDES = {
    "titleMedium": (17, "iOS sets list row names at 17 pt, Android 16 sp."),
    "bodyLarge": (17, "iOS sets body text at 17 pt, the Human Interface Guidelines size, Android 16 sp."),
    "bodyMedium": (15, "iOS sets previews at 15 pt, Android 14 sp."),
    "bodySmall": (13, "iOS sets timestamps and small text at 13 pt, Android 12 sp."),
}

# The Dynamic Type style each text style scales with, so the system text size scales everything.
IOS_DYNAMIC_TYPE = {
    "displayLarge": "largeTitle",
    "displayMedium": "largeTitle",
    "headlineLarge": "title",
    "headlineMedium": "title2",
    "titleLarge": "title3",
    "titleMedium": "headline",
    "bodyMedium": "subheadline",
    "bodySmall": "footnote",
    "ButtonLabelLarge": "title2",
    "ButtonLabelMedium": "title3",
    "ButtonLabelSmall": "headline",
}


def scaled_line_height(line_height: float, old: float, new: float) -> int:
    return math.floor(line_height * new / old + 0.5)


def with_ios_typography(styles: list[dict], sizes: list[dict]) -> tuple[list[dict], list[dict]]:
    """`styles` and `sizes` with the iOS text sizes applied and Android's kept beside them."""
    size_names = {size["name"] for size in sizes}
    style_names = {style["name"] for style in styles}
    for name in IOS_TEXT_SIZE_OVERRIDES:
        if name not in size_names:
            raise InputError(f"{TYPE_KT}: no {name}, which IOS_TEXT_SIZE_OVERRIDES overrides")
    for name in IOS_TEXT_STYLE_OVERRIDES:
        if name not in style_names:
            raise InputError(f"{TYPE_KT}: no {name}, which IOS_TEXT_STYLE_OVERRIDES overrides")
    for name in IOS_DYNAMIC_TYPE:
        if name not in style_names:
            raise InputError(f"{TYPE_KT}: no {name}, which IOS_DYNAMIC_TYPE names")

    new_sizes = []
    for size in sizes:
        if size["name"] in IOS_TEXT_SIZE_OVERRIDES:
            points, reason = IOS_TEXT_SIZE_OVERRIDES[size["name"]]
            if points == size["sp"]:
                raise InputError(f"{TYPE_KT}: {size['name']} is {points} on both platforms")
            size = {
                **size,
                "sp": points,
                "androidSp": size["sp"],
                "reason": reason,
                "comment": [*size["comment"], reason],
            }
        new_sizes.append(size)
    by_name = {size["name"]: size for size in new_sizes}

    new_styles = []
    for style in styles:
        override = IOS_TEXT_STYLE_OVERRIDES.get(style["name"])
        constant = style.get("fontSizeConstant")
        points = reason = None
        if override is not None:
            points, reason = override
        elif constant in IOS_TEXT_SIZE_OVERRIDES:
            points, reason = by_name[constant]["sp"], by_name[constant]["reason"]
        if points is not None:
            if points == style["fontSize"]:
                raise InputError(f"{TYPE_KT}: {style['name']} is {points} on both platforms")
            style = {
                **style,
                "fontSize": points,
                "lineHeight": scaled_line_height(style["lineHeight"], style["fontSize"], points),
                "androidFontSize": style["fontSize"],
                "androidLineHeight": style["lineHeight"],
                "reason": reason,
            }
            if override is not None:
                style["comment"] = [*style["comment"], reason]
        if style["name"] in IOS_DYNAMIC_TYPE:
            style = {**style, "dynamicTypeStyle": IOS_DYNAMIC_TYPE[style["name"]]}
        new_styles.append(style)
    return new_styles, new_sizes


def parse_named_values(text: str) -> dict:
    """The top-level `private val` and `internal val` colours of NyxColors.kt, by name."""
    names: dict = {}
    for match in re.finditer(r"^(?:private|internal) val (\w+) = ", text, re.M):
        opening = text.index("(", match.end())
        end = closing_parenthesis(text, opening) + 1
        if text[end : text.index("\n", end)].strip():
            raise InputError(f"{NYX_COLORS_KT}: {match.group(1)} goes on after its parenthesis")
        names[match.group(1)] = evaluate(text[match.end() : end], names)
    return names


def solid(color: int, alpha: float, background: int) -> int:
    """`NyxColors.solid`: `color` at `alpha` over the opaque `background`, as Compose's
    `copy(alpha =)` and `compositeOver` work it out in Float."""
    a = float32(alpha)
    out = 0xFF000000
    for shift in (16, 8, 0):
        source = float32(((color >> shift) & 0xFF) / 255)
        base = float32(((background >> shift) & 0xFF) / 255)
        value = float32(float32(source * a) + float32(base * float32(1 - a)))
        out |= int(float32(float32(value * 255) + 0.5)) << shift
    return out


def parse_color_scheme(text: str, key: str, palette: dict, names: dict) -> list[dict]:
    """The slots `materialScheme()` of Theme.kt sets, worked out over the palette `key`."""
    owner = PALETTES[key]
    body = re.search(r"fun NyxColors\.materialScheme\(\): ColorScheme \{(.*?)\n\}\n", text, re.S)
    if body is None:
        raise InputError(f"{THEME_KT}: no `fun NyxColors.materialScheme(): ColorScheme`")
    source = body.group(1)
    call = re.search(r"return ColorScheme\(", source)
    if call is None:
        raise InputError(f"{THEME_KT}: materialScheme() does not return ColorScheme(...)")
    opening = call.end() - 1
    arguments = source[opening + 1 : closing_parenthesis(source, opening)]
    locals_: dict[str, str] = {}
    for match in re.finditer(r"^\s*val (\w+) = (.+)$", source[: call.start()], re.M):
        locals_[match.group(1)] = match.group(2).strip()

    def resolve(expression: str) -> tuple[int, str | None, str | None]:
        """(argb, the palette field it is, the Kotlin expression when it is not a plain field)."""
        expression = expression.strip()
        if expression in locals_:
            return resolve(locals_[expression])
        if expression in palette and is_colour(palette[expression]):
            return palette[expression], f"{owner}.{expression}", None
        if expression in names and is_colour(names[expression]):
            return names[expression], None, expression
        if pair := re.fullmatch(r"solid\((\w+), (\d+(?:\.\d+)?)f\)", expression):
            base = resolve(pair.group(1))[0]
            return solid(base, float(pair.group(2)), palette["background"]), None, expression
        raise InputError(f"{THEME_KT}: materialScheme(): cannot read the value {expression!r}")

    scheme = []
    for argument in split_arguments(arguments):
        pair = re.fullmatch(r"(\w+)\s*=\s*(.+)", argument, re.S)
        if pair is None:
            raise InputError(f"{THEME_KT}: materialScheme(): unrecognised argument {argument!r}")
        argb, field, expression = resolve(pair.group(2))
        entry = {"slot": pair.group(1), "argb": argb}
        if field:
            entry["color"] = field
        else:
            entry["expression"] = expression
        scheme.append(entry)
    slots = [entry["slot"] for entry in scheme]
    if slots != SCHEME_SLOTS:
        raise InputError(f"{THEME_KT}: materialScheme() sets {slots}, the script expects {SCHEME_SLOTS}")
    return scheme


def parse_color_schemes(android: Path, palettes: dict[str, dict]) -> dict[str, list]:
    text = read(android, THEME_KT)
    names = parse_named_values(read(android, NYX_COLORS_KT))
    return {key: parse_color_scheme(text, key, palettes[key], names) for key in PALETTES}


# Fonts


def font_info(data: bytes, file: str) -> dict:
    """The PostScript name (name ID 6) and the OS/2 weight class of a TrueType font."""
    try:
        (count,) = struct.unpack_from(">H", data, 4)
        tables = {}
        for index in range(count):
            tag, _, offset, _ = struct.unpack_from(">4sIII", data, 12 + 16 * index)
            tables[tag] = offset
        (weight,) = struct.unpack_from(">H", data, tables[b"OS/2"] + 4)
        base = tables[b"name"]
        _, records, strings = struct.unpack_from(">HHH", data, base)
        names = {}
        for index in range(records):
            platform, _, language, name_id, length, offset = struct.unpack_from(
                ">HHHHHH", data, base + 6 + 12 * index
            )
            raw = data[base + strings + offset : base + strings + offset + length]
            if platform == 3 and language == 0x409:
                names.setdefault(name_id, raw.decode("utf-16-be"))
            elif platform == 1 and language == 0:
                names.setdefault(name_id, raw.decode("mac_roman"))
        return {"postScriptName": names[6], "weight": weight}
    except (KeyError, struct.error, UnicodeDecodeError):
        raise InputError(
            f"{FONT_DIR}/{file}: not a TrueType font with a PostScript name and OS/2 table"
        ) from None


def read_fonts(android: Path) -> dict:
    directory = android / FONT_DIR
    if not directory.is_dir():
        raise InputError(f"{FONT_DIR} is not a directory in {android}")
    fonts = {}
    for path in sorted(directory.glob("*.ttf")):
        data = path.read_bytes()
        fonts[path.stem] = {"file": path.name, "data": data, **font_info(data, path.name)}
    if not fonts:
        raise InputError(f"{FONT_DIR}: no .ttf fonts")
    return fonts


# Swift output


def header(*sources: str, carries_comments: bool = True) -> list[str]:
    lines = ["// Generated by scripts/tokens/gen_tokens.py from nyx-android"]
    lines += [f"// {source}" for source in sources]
    lines.append("// Do not edit: change the nyx-android source and run the script again.")
    if carries_comments:
        lines.append("// The comments on the tokens come from the Kotlin source.")
    lines.append("")
    return lines


def comment_lines(text: list[str], prefix: str) -> list[str]:
    """`text` as comment lines after `prefix`, its paragraphs rewrapped if a line is too long."""
    width = LINE_LENGTH - len(prefix) - 1
    if all(len(line) <= width for line in text):
        return [f"{prefix} {line}".rstrip() for line in text]
    paragraphs: list[list[str]] = [[]]
    for line in text:
        if line:
            paragraphs[-1].append(line)
        else:
            paragraphs.append([])
    lines: list[str] = []
    for paragraph in paragraphs:
        if lines:
            lines.append(prefix)
        wrapped = textwrap.wrap(
            " ".join(paragraph), width, break_long_words=False, break_on_hyphens=False
        )
        lines += [f"{prefix} {line}" for line in wrapped]
    return lines


def body_lines(items: list[dict], declaration) -> list[str]:
    """The declarations of `items` with their comments, indented two spaces, at most one blank line."""
    lines: list[str] = []
    for item in items:
        if item["kind"] == "blank":
            if lines and lines[-1]:
                lines.append("")
        elif item["kind"] == "comment":
            lines += comment_lines([item["text"]], "  //")
        else:
            line = f"  {declaration(item)}"
            if item["trailing"]:
                line += f"  // {item['trailing']}"
            lines.append(line)
    while lines and not lines[-1]:
        lines.pop()
    return lines


def argb_literal(argb: int) -> str:
    digits = f"{argb:08X}"
    return f"0x{digits[:4]}_{digits[4:]}"


def color_declaration(item: dict) -> str:
    return f"public static let {swift_name(item['name'])} = {swift_color(item['argb'])}"


def colors_swift(items: list[dict]) -> str:
    tokens = [item for item in items if item["kind"] == "token"]
    lines = header(COLOR_KT)
    lines += [
        "/// The colours of `Color.kt`, under their Android names in lowerCamelCase.",
        "public enum NyxColors {",
    ]
    lines += body_lines(items, color_declaration)
    lines += [
        "",
        "  /// Every colour with its Android name, in the order of `Color.kt`.",
        "  static let all: [(android: String, color: NyxColor)] = [",
    ]
    # swift-format drops the trailing comma of a one-element array.
    comma = "," if len(tokens) > 1 else ""
    lines += [f'    ("{t["name"]}", {swift_name(t["name"])}){comma}' for t in tokens]
    lines += ["  ]", "}", ""]
    return "\n".join(lines)


def swift_color(argb: int) -> str:
    return f"NyxColor(argb: {argb_literal(argb)})"


def palette_value(field: dict, value, indent: str) -> list[str]:
    """The lines of the argument `field` in a palette's initializer, without the comma."""
    name = field["name"]
    if field["type"] == "Boolean":
        return [f"{indent}{name}: {'true' if value else 'false'}"]
    if field["type"] == "Color":
        return [f"{indent}{name}: {swift_color(value)}"]
    one_line = f"{indent}{name}: [{', '.join(swift_color(argb) for argb in value)}]"
    if len(one_line) < LINE_LENGTH:
        return [one_line]
    return [f"{indent}{name}: [", *(f"{indent}  {swift_color(argb)}," for argb in value), f"{indent}]"]


SWIFT_PALETTE_TYPES = {"Boolean": "Bool", "Color": "NyxColor", "List<Color>": "[NyxColor]"}


def palette_swift(fields: list[dict], palettes: dict[str, dict]) -> str:
    lines = header(NYX_COLORS_KT)
    lines += [
        "/// The palettes of `NyxColors.kt`: every colour the app draws that the Material colour scheme",
        "/// has no slot for, in a dark and a light palette, under their Android names. The Kotlin class",
        "/// is called `NyxColors`; here that name is the colours of `Color.kt`.",
        "public struct NyxPalette: Hashable, Sendable {",
    ]
    for field in fields:
        lines += comment_lines(field["doc"], "  ///")
        lines.append(f"  public let {field['name']}: {SWIFT_PALETTE_TYPES[field['type']]}")
    lines += ["}", "", "extension NyxPalette {"]
    for key, name in PALETTES.items():
        lines += [f"  /// `{name}`.", f"  public static let {key} = NyxPalette("]
        for index, field in enumerate(fields):
            block = palette_value(field, palettes[key][field["name"]], "    ")
            block[-1] += "," if index < len(fields) - 1 else ""
            lines += block
        lines += ["  )", ""]
    lines += [
        "  /// Every colour field with its Android name, in the order of `NyxColors.kt`; a field of one",
        "  /// colour lists it alone.",
        "  var colors: [(android: String, colors: [NyxColor])] {",
        "    [",
    ]
    for field in fields:
        if field["type"] == "Color":
            lines.append(f'      ("{field["name"]}", [{field["name"]}]),')
        elif field["type"] == "List<Color>":
            lines.append(f'      ("{field["name"]}", {field["name"]}),')
    lines += ["    ]", "  }", "}", ""]
    return "\n".join(lines)


def with_override_comments(items: list[dict]) -> list[dict]:
    """`items` with the reason of each iOS override as a comment above its token."""
    result = []
    for item in items:
        if item["kind"] == "token" and "androidDp" in item:
            result.append({"kind": "comment", "text": f"iOS: {item['reason']}"})
            result.append({"kind": "comment", "text": f"Android: {swift_number(item['androidDp'])}."})
        result.append(item)
    return result


def dimensions_swift(items: list[dict]) -> str:
    tokens = [item for item in items if item["kind"] == "token"]
    lines = header(DIMENSIONS_KT)
    lines += [
        "import CoreGraphics",
        "",
        "/// The dimensions of `Dimensions.kt` under their Android names: one point per dp, times",
        "/// `NyxUIScale.factor` except for the hairline border widths.",
        "public enum NyxDimensions {",
    ]
    lines += body_lines(
        with_override_comments(items),
        lambda t: f"public static let {swift_name(t['name'])}: CGFloat = "
        + (swift_number(t["dp"]) if t.get("unscaled") else ui_number(t["dp"])),
    )
    lines += [
        "",
        "  /// Every dimension with its Android name, in the order of `Dimensions.kt`.",
        "  static let all: [(android: String, value: CGFloat)] = [",
    ]
    lines += [f'    ("{t["name"]}", {swift_name(t["name"])}),' for t in tokens]
    lines += ["  ]", "}", ""]
    return "\n".join(lines)


def family_case(name: str) -> str:
    return "systemDefault" if name == SYSTEM_FAMILY else swift_name(name)


def face_lines(face: dict, fonts: dict, indent: str, comma: bool = True) -> list[str]:
    font = fonts[face["font"]]
    return [
        f"{indent}NyxFontFace(",
        f"{indent}  weight: .{SWIFT_WEIGHTS[face['weight']]},",
        f'{indent}  fileName: "{face["font"]}",',
        f'{indent}  postScriptName: "{font["postScriptName"]}"',
        f"{indent})" + ("," if comma else ""),
    ]


def size_value(style: dict, key: str) -> str:
    """A size of a text style: the text size it names, or its number times the UI scale."""
    constant = style.get(f"{key}Constant")
    return swift_name(constant) if constant else ui_number(style[key])


def typography_swift(families: list[dict], styles: list[dict], sizes: list[dict], fonts: dict) -> str:
    lines = header(TYPE_KT, f"{FONT_DIR}/*.ttf")
    if sizes:
        lines += ["import CoreGraphics", ""]
    lines += [
        "/// The font families of `Type.kt`, under their Android names in lowerCamelCase, plus the",
        "/// platform's system font. The raw value is the Android name.",
        "public enum NyxFontFamily: String, CaseIterable, Sendable {",
    ]
    for family in families:
        if family["name"] == SYSTEM_FAMILY:
            lines.append("  /// `FontFamily.Default`: the platform's system font.")
        lines.append(f'  case {family_case(family["name"])} = "{family["name"]}"')
    lines += [
        "",
        "  /// The faces `Type.kt` declares for the family, by weight; empty for the system font.",
        "  public var faces: [NyxFontFace] {",
        "    switch self {",
    ]
    for family in families:
        lines.append(f"    case .{family_case(family['name'])}:")
        if not family["faces"]:
            lines.append("      return []")
            continue
        lines.append("      return [")
        # swift-format drops the trailing comma of a one-element array.
        for face in family["faces"]:
            lines += face_lines(face, fonts, "        ", comma=len(family["faces"]) > 1)
        lines.append("      ]")
    lines += ["    }", "  }", "}", ""]

    lines += [
        "extension NyxFontFace {",
        f"  /// Every font file in `Resources/Fonts`, copied from nyx-android `{FONT_DIR}`, by file",
        "  /// name.",
        "  static let bundled: [NyxFontFace] = [",
    ]
    for stem, font in fonts.items():
        lines += face_lines({"weight": font["weight"], "font": stem}, fonts, "    ")
    lines += ["  ]", "}", ""]

    lines += [
        "/// The text styles of `Type.kt`: the Material 3 slots its `Typography` sets, then the styles it",
        "/// declares on their own. Sizes, line heights and letter spacing are points, one point per sp,",
        "/// times `NyxUIScale.factor`.",
        "public enum NyxTypography {",
    ]
    for size in sizes:
        lines += comment_lines(size["comment"], "  ///")
        lines += [f"  public static let {swift_name(size['name'])}: CGFloat = {ui_number(size['sp'])}", ""]
    for index, style in enumerate(styles):
        if index:
            lines.append("")
        top_level = style["name"][0].isupper()
        lines += comment_lines(style["comment"], "  ///" if top_level else "  //")
        lines += [
            f"  public static let {swift_name(style['name'])} = NyxTextStyle(",
            f"    fontFamily: .{family_case(style['fontFamily'])},",
            f"    fontWeight: .{SWIFT_WEIGHTS[style['fontWeight']]},",
            f"    fontSize: {size_value(style, 'fontSize')},",
            f"    lineHeight: {ui_number(style['lineHeight'])},",
            f"    letterSpacing: {ui_number(style['letterSpacing'])}"
            + ("," if "dynamicTypeStyle" in style else ""),
        ]
        if "dynamicTypeStyle" in style:
            lines.append(f"    dynamicTypeStyle: .{style['dynamicTypeStyle']}")
        lines.append("  )")
    lines += [
        "",
        "  /// Every text style with its Android name, in the order of `Type.kt`.",
        "  static let all: [(android: String, style: NyxTextStyle)] = [",
    ]
    lines += [f'    ("{s["name"]}", {swift_name(s["name"])}),' for s in styles]
    lines += ["  ]"]
    if sizes:
        lines += [
            "",
            "  /// Every text size of `Type.kt` declared on its own, with its Android name.",
            "  static let sizes: [(android: String, value: CGFloat)] = [",
        ]
        # swift-format drops the trailing comma of a one-element array.
        comma = "," if len(sizes) > 1 else ""
        lines += [f'    ("{s["name"]}", {swift_name(s["name"])}){comma}' for s in sizes]
        lines += ["  ]"]
    lines += ["}", ""]
    return "\n".join(lines)


def scheme_declaration(key: str, scheme: list[dict]) -> list[str]:
    lines = [
        f"  /// `materialScheme()` of `Theme.kt` over the {key} palette: every slot is a colour of the",
        "  /// palette, or one worked out from it, which carries its Kotlin expression.",
        f"  public static let {key} = NyxColorScheme(",
    ]
    for index, entry in enumerate(scheme):
        comma = "," if index < len(scheme) - 1 else ""
        if "color" in entry:
            value = f"NyxPalette.{key}.{entry['color'].rpartition('.')[2]}{comma}"
        else:
            value = f"{swift_color(entry['argb'])}{comma}  // {entry['expression']}"
        lines.append(f"    {entry['slot']}: {value}")
    return lines + ["  )"]


def color_scheme_swift(schemes: dict[str, list[dict]]) -> str:
    lines = header(THEME_KT, NYX_COLORS_KT, carries_comments=False)
    lines += [
        "/// A Material 3 colour scheme: the slots of Compose's `ColorScheme`, which screens read as",
        "/// Android reads `MaterialTheme.colorScheme`.",
        "public struct NyxColorScheme: Hashable, Sendable {",
    ]
    lines += [f"  public let {entry['slot']}: NyxColor" for entry in schemes["dark"]]
    lines += ["}", "", "extension NyxColorScheme {"]
    for key, scheme in schemes.items():
        lines += scheme_declaration(key, scheme) + [""]
    lines += [
        "  /// Every slot of the scheme with its name, in the order of Compose's `darkColorScheme()`.",
        "  var slots: [(name: String, color: NyxColor)] {",
        "    [",
    ]
    lines += [f'      ("{entry["slot"]}", {entry["slot"]}),' for entry in schemes["dark"]]
    lines += ["    ]", "  }", "}", ""]
    return "\n".join(lines)


def hex_argb(argb: int) -> str:
    return f"0x{argb:08X}"


def palette_manifest(fields: list[dict], palettes: dict[str, dict], key: str) -> list[dict]:
    """The fields of one palette in order: a colour as `argb`, a list as `argbs`, a flag as `flag`."""
    entries = []
    for field in fields:
        value = palettes[key][field["name"]]
        if field["type"] == "Boolean":
            entries.append({"name": field["name"], "flag": value})
        elif field["type"] == "Color":
            entries.append({"name": field["name"], "argb": hex_argb(value)})
        else:
            entries.append({"name": field["name"], "argbs": [hex_argb(argb) for argb in value]})
    return entries


def manifest_json(
    colors: list[dict],
    palette: tuple[list[dict], dict[str, dict]],
    dimensions: list[dict],
    fonts: dict,
    families,
    styles,
    sizes,
    schemes: dict[str, list[dict]],
) -> str:
    manifest = {
        "generator": "scripts/tokens/gen_tokens.py",
        "sources": [
            COLOR_KT,
            NYX_COLORS_KT,
            DIMENSIONS_KT,
            TYPE_KT,
            THEME_KT,
            f"{FONT_DIR}/*.ttf",
        ],
        "colors": [
            {"name": c["name"], "argb": hex_argb(c["argb"])} for c in colors if c["kind"] == "token"
        ],
        "palettes": {key: palette_manifest(*palette, key) for key in PALETTES},
        "dimensions": [
            {
                key: value
                for key, value in {
                    "name": d["name"],
                    "dp": d["dp"],
                    "androidDp": d.get("androidDp"),
                    "iosOnly": True if d.get("iosOnly") else None,
                    "unscaled": True if d.get("unscaled") else None,
                    "reason": d.get("reason"),
                }.items()
                if value is not None
            }
            for d in dimensions
            if d["kind"] == "token"
        ],
        "fonts": [
            {
                "file": font["file"],
                "postScriptName": font["postScriptName"],
                "weight": font["weight"],
            }
            for font in fonts.values()
        ],
        "fontFamilies": [
            {
                "name": family["name"],
                "faces": [
                    {
                        "weight": face["weight"],
                        "font": face["font"],
                        "postScriptName": fonts[face["font"]]["postScriptName"],
                    }
                    for face in family["faces"]
                ],
            }
            for family in families
        ],
        "textSizes": [
            {
                key: size[key]
                for key in ["name", "sp", "androidSp", "reason"]
                if key in size
            }
            for size in sizes
        ],
        "textStyles": [
            {
                key: style[key]
                for key in [
                    "name",
                    *TEXT_STYLE_ARGUMENTS,
                    "androidFontSize",
                    "androidLineHeight",
                    "reason",
                ]
                if key in style
            }
            for style in styles
        ],
        "colorSchemes": {
            key: [
                {
                    name: value
                    for name, value in {**entry, "argb": hex_argb(entry["argb"])}.items()
                    if value is not None
                }
                for entry in scheme
            ]
            for key, scheme in schemes.items()
        },
    }
    return json.dumps(manifest, indent=2, ensure_ascii=False) + "\n"


# Driver


def outputs(android: Path) -> dict[str, bytes]:
    if not (android / THEME).is_dir():
        raise InputError(f"no nyx-android checkout at {android} (pass --android PATH)")
    fonts = read_fonts(android)
    colors = parse_colors(android)
    dimensions = with_ios_dimensions(parse_dimensions(android))
    families, styles, sizes = parse_typography(android, fonts)
    styles, sizes = with_ios_typography(styles, sizes)
    palette = parse_palettes(android)
    color_values = {c["name"]: c["argb"] for c in colors if c["kind"] == "token"}
    schemes = parse_color_schemes(android, palette[1])

    files = {
        f"{TOKENS}/NyxColors.swift": colors_swift(colors).encode(),
        f"{TOKENS}/NyxPalette.swift": palette_swift(*palette).encode(),
        f"{TOKENS}/NyxDimensions.swift": dimensions_swift(dimensions).encode(),
        f"{TOKENS}/NyxTypography.swift": typography_swift(families, styles, sizes, fonts).encode(),
        f"{TOKENS}/NyxColorScheme.swift": color_scheme_swift(schemes).encode(),
        MANIFEST: manifest_json(
            colors, palette, dimensions, fonts, families, styles, sizes, schemes
        ).encode(),
    }
    for font in fonts.values():
        files[f"{FONTS}/{font['file']}"] = font["data"]
    return files


def stale_fonts(files: dict[str, bytes]) -> list[str]:
    directory = REPO / FONTS
    if not directory.is_dir():
        return []
    return sorted(
        f"{FONTS}/{path.name}"
        for path in directory.iterdir()
        if path.is_file() and f"{FONTS}/{path.name}" not in files
    )


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Generate the NyxDesignSystem tokens from nyx-android."
    )
    parser.add_argument(
        "--android", type=Path, default=DEFAULT_ANDROID, help="the nyx-android checkout"
    )
    parser.add_argument("--check", action="store_true", help="exit 1 if an output would change")
    arguments = parser.parse_args()

    try:
        files = outputs(arguments.android.resolve())
    except InputError as error:
        print(f"gen_tokens: {error}", file=sys.stderr)
        return 2

    changed = [
        path
        for path, data in files.items()
        if not (REPO / path).is_file() or (REPO / path).read_bytes() != data
    ]
    removed = stale_fonts(files)
    if arguments.check:
        for path in changed:
            print(f"gen_tokens: out of date: {path}", file=sys.stderr)
        for path in removed:
            print(f"gen_tokens: not in nyx-android: {path}", file=sys.stderr)
        if changed or removed:
            print("gen_tokens: run python3 scripts/tokens/gen_tokens.py to update", file=sys.stderr)
            return 1
        print("gen_tokens: up to date")
        return 0

    for path in changed:
        target = REPO / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(files[path])
        print(f"gen_tokens: wrote {path}")
    for path in removed:
        (REPO / path).unlink()
        print(f"gen_tokens: removed {path}")
    if not changed and not removed:
        print("gen_tokens: up to date")
    return 0


if __name__ == "__main__":
    sys.exit(main())
