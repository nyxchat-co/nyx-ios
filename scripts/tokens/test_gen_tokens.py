#!/usr/bin/env python3
"""Tests of gen_tokens.py on a small nyx-android theme, the fixture below.

The expected values are typed by hand from the fixture, not taken from the script. TokenParityTests
checks the Swift tokens against the manifest the script writes in the same run, so it cannot see a
declaration the parser reads wrongly; these tests do. The fonts of the fixture are the copies in
Resources/Fonts.

Usage:
  python3 scripts/tokens/test_gen_tokens.py

Python 3 standard library only; no nyx-android checkout needed.
"""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True

import gen_tokens  # noqa: E402

KOTLIN_HEADER = "package com.nyx.nyxchat.ui.theme\n\n"

COLOR_KT = (
    KOTLIN_HEADER
    + """\
import androidx.compose.ui.graphics.Color

// Brand
val PrimaryBlue = Color(0xFF2E63C8)
val DarkMidnightBlue = Color(0x44576580) // rgba(87, 101, 128, 0.27)

val White = Color(0xFFFFFFFF)
"""
)

NYX_COLORS_KT = (
    KOTLIN_HEADER
    + """\
/**
 * Every colour the scheme has no slot for.
 */
@Immutable
class NyxColors(
    val isDark: Boolean,
    /** The window behind everything. */
    val background: Color,
    /** Text on [background]; the faint fills of a glass element at a low alpha. */
    val content: Color,
    /** Supporting text. */
    val contentSecondary: Color,
    val accentStops: List<Color>,
) {
    val accentBrush: Brush = diagonal(accentStops)
}

private val Ink = Color(0xFF090C10)
private val Stops = listOf(Color(0x4080AAFF), Color(0x4085A5FF))

val NyxDarkColors = NyxColors(
    isDark = true,
    background = Ink,
    content = Color(0xFFFFFFFF),
    contentSecondary = Color(0xFFFFFFFF).copy(alpha = 0.75f),
    accentStops = Stops,
)

val NyxLightColors = NyxColors(
    isDark = false,
    background = Color(0xFFF7F8FC),
    content = Ink,
    contentSecondary = Ink.copy(alpha = 0.62f),
    accentStops = listOf(
        Color(0x6680AAFF),
        Color(0x6685A5FF),
    ),
)
"""
)

DIMENSIONS_KT = (
    KOTLIN_HEADER
    + """\
import androidx.compose.ui.unit.dp

object Dimensions {
    // Spacing
    val spacingSmall = 8.dp
    val borderThin = 0.5.dp
    val reactionChipHitHeight = 48.dp
    val messageRunGap = 12.dp
}
"""
)

FAMILIES = """\
val BricolageGrotesque =
    FontFamily(
        Font(R.font.bricolage_grotesque_regular, FontWeight.Normal),
        Font(R.font.bricolage_grotesque_medium, FontWeight.Medium),
    )

val Inter =
    FontFamily(
        Font(R.font.inter_regular, FontWeight.Normal),
    )
"""

STYLES = """\
val Typography =
    Typography(
        // Large headings
        displayLarge =
        TextStyle(
            fontFamily = BricolageGrotesque,
            fontWeight = FontWeight.Normal,
            fontSize = 48.sp,
            lineHeight = 56.sp,
            letterSpacing = (-2.4).sp,
        ),
        bodyLarge =
        TextStyle(
            fontFamily = Inter,
            fontWeight = FontWeight.Normal,
            fontSize = 16.sp,
            lineHeight = 24.sp,
            letterSpacing = 0.sp,
        ),
        labelLarge =
        TextStyle(
            fontFamily = FontFamily.Default,
            fontWeight = FontWeight.SemiBold,
            fontSize = 17.sp,
            lineHeight = 22.sp,
            letterSpacing = (-0.408).sp,
        ),
    )

/** One size for the composer and the bubble. */
val ChatTextSize = 14.5.sp

/**
 * Body text inside a chat message bubble.
 */
val ChatMessageBody =
    TextStyle(
        fontFamily = BricolageGrotesque,
        fontWeight = FontWeight.Medium,
        fontSize = ChatTextSize,
        lineHeight = 20.5.sp,
        letterSpacing = 0.sp,
    )
"""

SCHEME_SLOTS = ["primary", *gen_tokens.SCHEME_SLOTS[1:]]

THEME_KT = (
    KOTLIN_HEADER
    + """\
private fun NyxColors.materialScheme(): ColorScheme {
    val container = solid(content, 0.08f)
    return ColorScheme(
        primary = content,
"""
    + "".join(
        f"        {slot} = {'container' if slot == 'surfaceVariant' else 'Ink' if slot == 'scrim' else 'background'},\n"
        for slot in SCHEME_SLOTS[1:]
    )
    + """\
    )
}
"""
)

FONTS = ["bricolage_grotesque_regular", "bricolage_grotesque_medium", "inter_regular"]


def type_kt(families: str = FAMILIES) -> str:
    return (
        KOTLIN_HEADER
        + "import androidx.compose.ui.text.font.Font\n\n"
        + families
        + "\n"
        + STYLES
    )


class GeneratorTests(unittest.TestCase):
    def setUp(self) -> None:
        self.android = Path(tempfile.mkdtemp(prefix="gen_tokens_test_"))
        self.addCleanup(shutil.rmtree, self.android)
        self.write(gen_tokens.COLOR_KT, COLOR_KT)
        self.write(gen_tokens.NYX_COLORS_KT, NYX_COLORS_KT)
        self.write(gen_tokens.DIMENSIONS_KT, DIMENSIONS_KT)
        self.write(gen_tokens.TYPE_KT, type_kt())
        self.write(gen_tokens.THEME_KT, THEME_KT)
        fonts = self.android / gen_tokens.FONT_DIR
        fonts.mkdir(parents=True)
        for font in FONTS:
            source = gen_tokens.REPO / gen_tokens.FONTS / f"{font}.ttf"
            shutil.copyfile(source, fonts / f"{font}.ttf")

    def write(self, path: str, text: str) -> None:
        target = self.android / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="utf-8")

    def manifest(self) -> dict:
        return json.loads(gen_tokens.outputs(self.android)[gen_tokens.MANIFEST])

    def swift(self, name: str) -> str:
        return gen_tokens.outputs(self.android)[f"{gen_tokens.TOKENS}/{name}"].decode()

    def run_script(self) -> subprocess.CompletedProcess:
        return subprocess.run(
            [sys.executable, "-B", gen_tokens.__file__, "--check", "--android", self.android],
            capture_output=True,
            text=True,
        )

    def test_colors(self) -> None:
        self.assertEqual(
            self.manifest()["colors"],
            [
                {"name": "PrimaryBlue", "argb": "0xFF2E63C8"},
                {"name": "DarkMidnightBlue", "argb": "0x44576580"},
                {"name": "White", "argb": "0xFFFFFFFF"},
            ],
        )
        self.assertIn(
            "  public static let darkMidnightBlue = NyxColor(argb: 0x4457_6580)"
            "  // rgba(87, 101, 128, 0.27)\n",
            self.swift("NyxColors.swift"),
        )

    def test_palettes(self) -> None:
        palettes = self.manifest()["palettes"]
        self.assertEqual(
            palettes["dark"],
            [
                {"name": "isDark", "flag": True},
                {"name": "background", "argb": "0xFF090C10"},
                {"name": "content", "argb": "0xFFFFFFFF"},
                {"name": "contentSecondary", "argb": "0xBFFFFFFF"},
                {"name": "accentStops", "argbs": ["0x4080AAFF", "0x4085A5FF"]},
            ],
        )
        self.assertEqual(
            palettes["light"],
            [
                {"name": "isDark", "flag": False},
                {"name": "background", "argb": "0xFFF7F8FC"},
                {"name": "content", "argb": "0xFF090C10"},
                {"name": "contentSecondary", "argb": "0x9E090C10"},
                {"name": "accentStops", "argbs": ["0x6680AAFF", "0x6685A5FF"]},
            ],
        )

    def test_transparent_is_a_colour(self) -> None:
        self.assertEqual(gen_tokens.evaluate("Color.Transparent", {}), 0x00000000)

    def test_alpha_is_rounded_as_compose_does(self) -> None:
        def content_secondary(alpha: str) -> str:
            copy = "Color(0xFFFFFFFF).copy(alpha = {}f)"
            self.write(
                gen_tokens.NYX_COLORS_KT,
                NYX_COLORS_KT.replace(copy.format("0.75"), copy.format(alpha)),
            )
            palette = {entry["name"]: entry for entry in self.manifest()["palettes"]["dark"]}
            return palette["contentSecondary"]["argb"]

        # alpha * 255 + 0.5 in Float, then truncated
        for alpha, argb in [
            ("0", "0x00FFFFFF"),
            ("0.1", "0x1AFFFFFF"),
            ("0.15", "0x26FFFFFF"),
            ("0.5", "0x80FFFFFF"),
            ("1", "0xFFFFFFFF"),
        ]:
            with self.subTest(alpha=alpha):
                self.assertEqual(content_secondary(alpha), argb)

    def test_palette_swift(self) -> None:
        swift = self.swift("NyxPalette.swift")
        self.assertIn("  public let isDark: Bool\n", swift)
        # A KDoc becomes a doc comment, its [links] code spans.
        self.assertIn(
            "  /// Text on `background`; the faint fills of a glass element at a low alpha.\n"
            "  public let content: NyxColor\n",
            swift,
        )
        self.assertIn("  public let accentStops: [NyxColor]\n", swift)
        self.assertIn(
            "  public static let dark = NyxPalette(\n    isDark: true,\n"
            "    background: NyxColor(argb: 0xFF09_0C10),\n",
            swift,
        )
        self.assertIn(
            "    accentStops: [NyxColor(argb: 0x6680_AAFF), NyxColor(argb: 0x6685_A5FF)]\n  )\n",
            swift,
        )
        self.assertIn('      ("accentStops", accentStops),\n', swift)
        self.assertNotIn('("isDark"', swift)

    def test_palette_in_another_form_stops_the_script(self) -> None:
        for change, message in [
            ("content = Color(0xFFFFFFFF),", "content = Color(0xFFFFFFFF)"),
            ("background = Ink,", "background = Missing,"),
            ("background = Ink,", "background = true,"),
            ("accentStops = Stops,", "accentStops = Color(0xFFFFFFFF),"),
            ("accentStops = Stops,", "accentStops = Stops,\n    shadow = Ink,"),
            ("content = Color(0xFFFFFFFF),\n", ""),
            ("copy(alpha = 0.75f)", "copy(alpha = 1.5f)"),
            ("copy(alpha = 0.75f)", "copy(alpha = ALPHA)"),
            ("val contentSecondary: Color,", "val contentSecondary: Int,"),
            ("val isDark: Boolean,", "val isDark: Boolean,\n    val background: Color,"),
        ]:
            with self.subTest(change=change, message=message):
                self.write(gen_tokens.NYX_COLORS_KT, NYX_COLORS_KT.replace(change, message, 1))
                with self.assertRaises(gen_tokens.InputError):
                    gen_tokens.outputs(self.android)
                result = self.run_script()
                self.assertEqual(result.returncode, 2, result.stderr)

    def test_dimensions(self) -> None:
        dimensions = self.manifest()["dimensions"]
        self.assertEqual(
            dimensions[:4],
            [
                {"name": "spacingSmall", "dp": 8},
                {"name": "borderThin", "dp": 0.5},
                {
                    "name": "reactionChipHitHeight",
                    "dp": 44,
                    "androidDp": 48,
                    "reason": dimensions[2]["reason"],
                },
                {
                    "name": "messageRunGap",
                    "dp": 8,
                    "androidDp": 12,
                    "reason": dimensions[3]["reason"],
                },
            ],
        )
        self.assertTrue(dimensions[2]["reason"] and dimensions[3]["reason"])
        ios_only = dimensions[4:]
        self.assertEqual(
            [d["name"] for d in ios_only],
            [
                "reactionChipInset",
                "reactionChipEmojiSize",
                "messageJoinedCornerRadius",
                "composerControlSize",
                "selectionIndicatorSize",
                "selectionCheckSize",
                "settingsSectionSpacing",
                "settingsInlineFieldCornerRadius",
                "whistleMessageFieldMinHeight",
                "torBridgeFieldMinHeight",
            ],
        )
        self.assertTrue(all(d["iosOnly"] and d["reason"] for d in ios_only))
        swift = self.swift("NyxDimensions.swift")
        self.assertIn("  public static let borderThin: CGFloat = 0.5\n", swift)
        self.assertIn("  public static let reactionChipHitHeight: CGFloat = 44\n", swift)
        self.assertIn("  // Android: 48.\n", swift)

    def test_ios_override_equal_to_android_is_refused(self) -> None:
        self.write(
            gen_tokens.DIMENSIONS_KT,
            DIMENSIONS_KT.replace("reactionChipHitHeight = 48.dp", "reactionChipHitHeight = 44.dp"),
        )
        with self.assertRaisesRegex(gen_tokens.InputError, "is 44 on both platforms"):
            gen_tokens.outputs(self.android)

    def test_ios_only_dimension_android_gained_is_refused(self) -> None:
        self.write(
            gen_tokens.DIMENSIONS_KT,
            DIMENSIONS_KT.replace("    val messageRunGap", "    val composerControlSize = 48.dp\n    val messageRunGap"),
        )
        with self.assertRaisesRegex(gen_tokens.InputError, "composerControlSize"):
            gen_tokens.outputs(self.android)

    def test_text_styles(self) -> None:
        def style(name, family, weight, size, line, spacing):
            return {
                "name": name,
                "fontFamily": family,
                "fontWeight": weight,
                "fontSize": size,
                "lineHeight": line,
                "letterSpacing": spacing,
            }

        self.assertEqual(
            self.manifest()["textStyles"],
            [
                style("displayLarge", "BricolageGrotesque", 400, 48, 56, -2.4),
                style("bodyLarge", "Inter", 400, 16, 24, 0),
                style("labelLarge", "FontFamily.Default", 600, 17, 22, -0.408),
                style("ChatMessageBody", "BricolageGrotesque", 500, 14.5, 20.5, 0),
            ],
        )
        swift = self.swift("NyxTypography.swift")
        self.assertIn("    letterSpacing: -2.4\n", swift)
        self.assertIn("    letterSpacing: -0.408\n", swift)
        self.assertIn("  /// Body text inside a chat message bubble.\n", swift)

    def test_text_size_constant(self) -> None:
        self.assertEqual(self.manifest()["textSizes"], [{"name": "ChatTextSize", "sp": 14.5}])
        swift = self.swift("NyxTypography.swift")
        self.assertIn(
            "  /// One size for the composer and the bubble.\n"
            "  public static let chatTextSize: CGFloat = 14.5\n",
            swift,
        )
        self.assertIn("    fontSize: chatTextSize,\n", swift)
        self.assertIn('    ("ChatTextSize", chatTextSize)\n', swift)

    def test_text_size_that_is_not_a_plain_constant_stops_the_script(self) -> None:
        for size in ["(14.5).sp", "14.5.sp + 1.sp", "Dp(14.5f)"]:
            with self.subTest(size=size):
                self.write(
                    gen_tokens.TYPE_KT,
                    type_kt().replace("val ChatTextSize = 14.5.sp", f"val ChatTextSize = {size}"),
                )
                with self.assertRaises(gen_tokens.InputError):
                    gen_tokens.outputs(self.android)

    def test_font_families(self) -> None:
        self.assertEqual(
            self.manifest()["fontFamilies"],
            [
                {
                    "name": "BricolageGrotesque",
                    "faces": [
                        {
                            "weight": 400,
                            "font": "bricolage_grotesque_regular",
                            "postScriptName": "BricolageGrotesque-Regular",
                        },
                        {
                            "weight": 500,
                            "font": "bricolage_grotesque_medium",
                            "postScriptName": "BricolageGrotesque-Medium",
                        },
                    ],
                },
                {
                    "name": "Inter",
                    "faces": [
                        {
                            "weight": 400,
                            "font": "inter_regular",
                            "postScriptName": "Inter18pt-Regular",
                        }
                    ],
                },
                {"name": "FontFamily.Default", "faces": []},
            ],
        )

    def test_color_schemes(self) -> None:
        schemes = {
            key: {entry["slot"]: entry for entry in scheme}
            for key, scheme in self.manifest()["colorSchemes"].items()
        }
        dark, light = schemes["dark"], schemes["light"]
        self.assertEqual(len(dark), 36)
        self.assertEqual(len(light), 36)
        self.assertEqual(
            dark["primary"], {"slot": "primary", "argb": "0xFFFFFFFF", "color": "NyxDarkColors.content"}
        )
        self.assertEqual(
            dark["surface"],
            {"slot": "surface", "argb": "0xFF090C10", "color": "NyxDarkColors.background"},
        )
        self.assertEqual(
            light["onBackground"],
            {"slot": "onBackground", "argb": "0xFFF7F8FC", "color": "NyxLightColors.background"},
        )
        # A top-level colour of NyxColors.kt carries its name, not a palette field.
        self.assertEqual(dark["scrim"], {"slot": "scrim", "argb": "0xFF090C10", "expression": "Ink"})
        # `solid(content, 0.08f)`: white at 8 % over the dark background, ink at 8 % over the light one.
        self.assertEqual(dark["surfaceVariant"]["argb"], "0xFF1D1F23")
        self.assertEqual(light["surfaceVariant"]["argb"], "0xFFE4E5E9")
        self.assertEqual(dark["surfaceVariant"]["expression"], "solid(content, 0.08f)")
        swift = self.swift("NyxColorScheme.swift")
        self.assertIn("    primary: NyxPalette.dark.content,\n", swift)
        self.assertIn("    background: NyxPalette.light.background,\n", swift)
        self.assertIn("    scrim: NyxColor(argb: 0xFF09_0C10),  // Ink\n", swift)

    def test_scheme_that_is_not_materialScheme_stops_the_script(self) -> None:
        self.write(gen_tokens.THEME_KT, THEME_KT.replace("fun NyxColors.materialScheme()", "fun other()"))
        with self.assertRaisesRegex(gen_tokens.InputError, "no `fun NyxColors.materialScheme"):
            gen_tokens.outputs(self.android)

    def test_scheme_slot_with_another_value_stops_the_script(self) -> None:
        for change in [
            "primary = Missing,",
            "primary = isDark,",
            "primary = solid(Missing, 0.5f),",
            "nope = content,",
        ]:
            with self.subTest(change=change):
                theme = THEME_KT.replace("primary = content,", change, 1)
                self.write(gen_tokens.THEME_KT, theme)
                with self.assertRaises(gen_tokens.InputError):
                    gen_tokens.outputs(self.android)

    def test_outputs_are_deterministic(self) -> None:
        self.assertEqual(gen_tokens.outputs(self.android), gen_tokens.outputs(self.android))

    def test_font_entry_in_another_form_stops_the_script(self) -> None:
        for entry in [
            "Font(R.font.inter_regular, weight = FontWeight.Normal)",
            "Font(resId = R.font.inter_regular, weight = FontWeight.Normal)",
            "Font(R.font.inter_regular, FontWeight.Normal, FontStyle.Italic)",
            "Font(R.font.inter_regular)",
        ]:
            for place, families in [
                (
                    "the only face of Inter",
                    FAMILIES.replace("Font(R.font.inter_regular, FontWeight.Normal)", entry),
                ),
                (
                    "a third face of BricolageGrotesque",
                    FAMILIES.replace("FontWeight.Medium),", f"FontWeight.Medium),\n        {entry},"),
                ),
            ]:
                with self.subTest(entry=entry, place=place):
                    self.write(gen_tokens.TYPE_KT, type_kt(families))
                    with self.assertRaisesRegex(gen_tokens.InputError, "is not in the form"):
                        gen_tokens.outputs(self.android)
                    result = self.run_script()
                    self.assertEqual(result.returncode, 2, result.stderr)
                    self.assertIn(entry, result.stderr)

    def test_font_entry_over_lines_is_read(self) -> None:
        families = FAMILIES.replace(
            "Font(R.font.inter_regular, FontWeight.Normal),",
            "Font(\n            R.font.inter_regular,\n            FontWeight.Normal,\n        ),",
        )
        self.write(gen_tokens.TYPE_KT, type_kt(families))
        inter = next(f for f in self.manifest()["fontFamilies"] if f["name"] == "Inter")
        self.assertEqual([face["font"] for face in inter["faces"]], ["inter_regular"])

    def test_negative_sp_keeps_its_sign(self) -> None:
        self.write(gen_tokens.TYPE_KT, type_kt().replace("(-2.4).sp", "-2.4.sp"))
        styles = {style["name"]: style for style in self.manifest()["textStyles"]}
        self.assertEqual(styles["displayLarge"]["letterSpacing"], -2.4)


if __name__ == "__main__":
    unittest.main()
