#!/usr/bin/env python3
"""Converts the string resources of nyx-android into the string catalogs of nyx-ios.

Reads every strings*.xml and plurals.xml in app/src/main/res/values*/ of nyx-android (English in
values/, plus ar, de, es, fa, fr, it, ja, ko, pt, ru, sr and zh) and writes:

- Packages/NyxLogic/Sources/NyxL10n/Resources/Localizable.xcstrings: every string and plural, keyed
  by its Android resource name, in the 13 languages.
- Packages/NyxLogic/Sources/NyxL10n/L10nKey.swift: the enums L10nKey (one case per string) and
  L10nPluralKey (one case per plural).
- App/InfoPlist.xcstrings: the usage descriptions of App/Info.plist. The ones with an Android
  equivalent (USAGE_DESCRIPTIONS) take its text in every language; the others keep the English of
  App/Info.plist and wait for a translation. A usage description is the system's only text for its
  permission, so an equivalent names every use of the permission, not one screen's use of it.

The conversion:

- Android locales map to Apple localizations: zh is zh-Hans, sr is sr-Latn (the Android Serbian is
  written in Latin script), pt stays pt (the Android Portuguese is Brazilian), the rest are
  unchanged.
- Text is read as aapt2 reads it: XML entities decoded, leading and trailing whitespace trimmed,
  runs of whitespace collapsed to one space outside double quotes, unescaped double quotes
  dropped, and the escapes \\' \\" \\\\ \\n \\t \\@ \\? \\# \\uXXXX resolved.
- Format specifiers: %s and %d become %@ and %lld, %1$s and %2$d become %1$@ and %2$lld; %% stays.
  Any other specifier stops the script.
- A plural's text formats in its count alone (L10n.plural passes the count as its one argument),
  so it has at most one specifier, %d or %1$d. Any other stops the script.
- A plural gets exactly the CLDR categories its language uses for whole numbers. A category the
  language uses but Android leaves out takes the text of "other", which is what Android shows for
  it; a category the language does not use (Android's Serbian "many") is dropped, as Android never
  picks it.
- translatable="false" strings are kept in English only and marked shouldTranslate false.
- ANDROID_ONLY_KEYS and ANDROID_ONLY_PREFIXES are left out: Android strings that name a Google Play
  address or take a push provider.

A few Android strings are untrue on iOS: they name Google's push service and Google Play
services, Android settings, or a restart that iOS does not need. scripts/l10n/ios_overrides.json
words each of them for iOS, in every language Android has it in, with a comment the catalog keeps.
Its texts are written as the catalog holds them (%1$@, %lld) and take the format specifiers of the
Android texts they replace, so the code formats a key the same way on both platforms; an entry
whose iOS text names fewer of them (iOS has no calls) lists the Android specifiers it leaves out
under "drops". A key that
Android no longer has, a missing or extra language, or other specifiers stop the script.

A few strings exist on iOS only, such as the share extension's message. scripts/l10n/ios_additions.json
holds each of them in all 13 languages, with a comment the catalog keeps. A key that Android has
(an addition never replaces an Android string, an override does), a missing or extra language, or a
% that is no format specifier stops the script.

Output is deterministic (sorted keys). With --check the script writes nothing and exits 1 when a
committed file differs from what it would write.

Usage: python3 scripts/l10n/android_to_xcstrings.py [--android ../nyx-android] [--check]
"""

from __future__ import annotations

import argparse
import json
import plistlib
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
CATALOG = REPO / "Packages/NyxLogic/Sources/NyxL10n/Resources/Localizable.xcstrings"
KEYS_SWIFT = REPO / "Packages/NyxLogic/Sources/NyxL10n/L10nKey.swift"
INFO_PLIST = REPO / "App/Info.plist"
INFO_PLIST_CATALOG = REPO / "App/InfoPlist.xcstrings"
IOS_OVERRIDES = REPO / "scripts/l10n/ios_overrides.json"
IOS_ADDITIONS = REPO / "scripts/l10n/ios_additions.json"

SOURCE_LANGUAGE = "en"

# The app's Google Play page (iOS links the App Store page from AppConstants.Update), the push
# provider's notice, the name of an Android notification channel and the warning that Android
# restricts a background app (iOS has no such setting).
ANDROID_ONLY_KEYS = {
    # The App Store lists only the plans other than the one held.
    "paywall_already_this_plan",
    "update_store_link",
    "tor_for_all_enable_notifications_unifiedpush",
    "notification_channel_presence",
    "presence_warning_background",
    # The exact-alarm permission of Android, the Android channel of the note reminders, and the
    # closed-app delivery line that names Google Play services.
    "notification_channel_reminders",
    "reminder_exact_allow",
    "reminder_exact_later",
    "reminder_exact_text",
    "reminder_exact_title",
    "settings_closed_app_delivery_missing",
    # The state texts of switches iOS no longer has.
    "tor_for_all_state_on",
    "tor_for_all_state_off",
    # The maximum anonymity sheet has iOS wording of its own: max_anon_* in ios_additions.json.
    "max_anonymity_title",
    "max_anonymity_cost_slow",
    "max_anonymity_cost_calls",
    "max_anonymity_cost_battery",
    "max_anonymity_cost_existing",
    "max_anonymity_cost_timing",
    "max_anonymity_turn_on",
    "max_anonymity_cancel",
    "max_anonymity_off_note",
    # The UnifiedPush consent and hint name Google; iOS has APNs only.
    "push_app_consent_message",
    "push_no_distributor_hint",
    # The same four texts for the Android build without Google.
    "privacy_level_standard_description_push_app",
    "privacy_level_tor_description_push_app",
    "push_no_distributor_hint_own_connection",
    "settings_closed_app_delivery_missing_push_app",
    # Google Play's own unreachable text; iOS words it as subscription_unavailable.
    "paywall_play_unavailable",
    # The start-with-the-phone notice of some Android makers.
    "auto_launch_title",
    "auto_launch_message",
    # The notice of an Android maker whose lock screen hides the ring.
    "lock_screen_calls_hidden_title",
    "lock_screen_calls_hidden_message",
    # The first PIN after the Android update that renews the biometric key.
    "login_pin_first",
}

# The choice of a push provider, UnifiedPush or Google, and the push switches. iOS has APNs only,
# chosen by the privacy level.
ANDROID_ONLY_PREFIXES = (
    "settings_background_delivery_",
    "settings_privacy_background_delivery",
    "wake_stay_connected_",
)

# Android resource directory -> Apple localization.
LOCALES = {
    "values": "en",
    "values-ar": "ar",
    "values-de": "de",
    "values-es": "es",
    "values-fa": "fa",
    "values-fr": "fr",
    "values-it": "it",
    "values-ja": "ja",
    "values-ko": "ko",
    "values-pt": "pt",
    "values-ru": "ru",
    "values-sr": "sr-Latn",
    "values-zh": "zh-Hans",
}

# The CLDR plural categories each language uses for whole numbers.
PLURAL_CATEGORIES = {
    "en": ("one", "other"),
    "ar": ("zero", "one", "two", "few", "many", "other"),
    "fa": ("one", "other"),
    "de": ("one", "other"),
    "es": ("one", "many", "other"),
    "fr": ("one", "many", "other"),
    "it": ("one", "many", "other"),
    "ja": ("other",),
    "ko": ("other",),
    "pt": ("one", "many", "other"),
    "ru": ("one", "few", "many", "other"),
    "sr-Latn": ("one", "few", "other"),
    "zh-Hans": ("other",),
}

# Usage descriptions of App/Info.plist -> the Android string that says the same. None yet: the
# Android rationale texts each name one use of their permission (camera_permission_message the
# photo, attachment_voice_permission_message the voice message), where NSCameraUsageDescription
# also names videos and QR codes and NSMicrophoneUsageDescription the sound of videos.
USAGE_DESCRIPTIONS: dict[str, str] = {}

ASCII_WHITESPACE = " \t\n\r\f\v"

# An Android format specifier: optional argument index, flags, width, precision, conversion.
SPECIFIER = re.compile(r"%(?:(\d+)\$)?([-#+ 0,(<]*)(\d+)?(\.\d+)?([a-zA-Z%])")

# A format specifier as the catalog writes it, or %%.
APPLE_SPECIFIER = re.compile(r"%(?:\d+\$)?(?:@|lld)|%%")

SWIFT_LINE_LIMIT = 100


class ConversionError(Exception):
    pass


def resource_text(element: ET.Element, where: str) -> str:
    """The text of a <string> or <item> as Android shows it."""
    if len(element):
        raise ConversionError(f"{where}: markup inside a string is not supported")
    raw = (element.text or "").strip(ASCII_WHITESPACE)
    if raw.startswith(("@", "?")):
        raise ConversionError(f"{where}: resource references are not supported")
    out: list[str] = []
    quoted = False
    last_was_space = False
    i = 0
    while i < len(raw):
        c = raw[i]
        i += 1
        if not quoted and c in ASCII_WHITESPACE:
            if not last_was_space:
                out.append(" ")
                last_was_space = True
            continue
        last_was_space = False
        if c == "\\":
            if i == len(raw):
                break
            e = raw[i]
            i += 1
            if e == "n":
                out.append("\n")
            elif e == "t":
                out.append("\t")
            elif e == "u":
                digits = raw[i : i + 4]
                if not re.fullmatch(r"[0-9a-fA-F]{4}", digits):
                    raise ConversionError(f"{where}: bad \\u escape")
                out.append(chr(int(digits, 16)))
                i += 4
            else:
                out.append(e)
        elif c == '"':
            quoted = not quoted
        elif c == "'" and not quoted:
            raise ConversionError(f"{where}: unescaped apostrophe")
        else:
            out.append(c)
    return "".join(out)


def apple_format(text: str, where: str) -> str:
    """The text with its Android format specifiers rewritten for Foundation."""
    indexed = set()

    def replace(match: re.Match[str]) -> str:
        index, flags, width, precision, conversion = match.groups()
        if conversion == "%" and not (index or flags or width or precision):
            return "%%"
        if flags or width or precision or conversion not in ("s", "d"):
            raise ConversionError(f"{where}: unsupported format specifier {match.group(0)!r}")
        indexed.add(index is not None)
        prefix = f"%{index}$" if index else "%"
        return prefix + ("@" if conversion == "s" else "lld")

    converted = SPECIFIER.sub(replace, text)
    if len(indexed) > 1:
        raise ConversionError(f"{where}: mixes indexed and unindexed format specifiers")
    if "%" in SPECIFIER.sub("", text):
        raise ConversionError(f"{where}: a % that is not a format specifier")
    return converted


def plural_item_text(item: ET.Element, where: str) -> str:
    """The text of a plural <item>, which formats in the count alone: as Android writes it, it
    has no specifier, or one %d or %1$d."""
    text = resource_text(item, where)
    specifiers = [m.group(1, 5) for m in SPECIFIER.finditer(text) if m.group(5) != "%"]
    if specifiers not in ([], [(None, "d")], [("1", "d")]):
        raise ConversionError(f"{where}: a plural takes its count only, as one %d or %1$d")
    return apple_format(text, where)


def read_locale(directory: Path, language: str):
    """The strings, the plurals and the untranslatable keys of one resource directory."""
    strings: dict[str, str] = {}
    plurals: dict[str, dict[str, str]] = {}
    untranslatable: set[str] = set()
    files = sorted(directory.glob("strings*.xml")) + sorted(directory.glob("plurals.xml"))
    for path in files:
        root = ET.parse(path).getroot()
        for element in root:
            name = element.get("name")
            if name is None:
                raise ConversionError(
                    f"{path.parent.name}/{path.name}: <{element.tag}> has no name"
                )
            if name in ANDROID_ONLY_KEYS or name.startswith(ANDROID_ONLY_PREFIXES):
                continue
            where = f"{path.parent.name}/{path.name}: {name}"
            if element.tag == "string":
                if element.get("formatted") is not None:
                    raise ConversionError(f"{where}: formatted= is not supported")
                if name in strings or name in plurals:
                    raise ConversionError(f"{where}: duplicate key")
                strings[name] = apple_format(resource_text(element, where), where)
                if element.get("translatable") == "false":
                    untranslatable.add(name)
            elif element.tag == "plurals":
                if name in strings or name in plurals:
                    raise ConversionError(f"{where}: duplicate key")
                items: dict[str, str] = {}
                for item in element:
                    quantity = item.get("quantity")
                    item_where = f"{where} [{quantity}]"
                    if item.tag != "item" or quantity is None:
                        raise ConversionError(f"{item_where}: not a plural item")
                    items[quantity] = plural_item_text(item, item_where)
                if "other" not in items:
                    raise ConversionError(f"{where}: plural without 'other'")
                plurals[name] = {
                    category: items.get(category, items["other"])
                    for category in PLURAL_CATEGORIES[language]
                }
                if element.get("translatable") == "false":
                    untranslatable.add(name)
            else:
                raise ConversionError(f"{where}: <{element.tag}> is not supported")
    return strings, plurals, untranslatable


def check_serbian_script(strings: dict[str, str], plurals: dict[str, dict[str, str]]) -> None:
    """Stops when the Serbian text is mostly Cyrillic, which would make sr-Latn the wrong
    localization."""
    text = "".join(strings.values()) + "".join(
        "".join(variants.values()) for variants in plurals.values()
    )
    latin = len(re.findall(r"[A-Za-zČĆĐŠŽčćđšž]", text))
    cyrillic = len(re.findall(r"[\u0400-\u04FF]", text))
    if cyrillic > latin:
        raise ConversionError("values-sr is mostly Cyrillic: map it to sr, not sr-Latn")


def read_android(res: Path):
    """Every language's strings and plurals, plus the untranslatable keys of English."""
    for directory in sorted(res.glob("values*")):
        has_strings = any(directory.glob("strings*.xml")) or (directory / "plurals.xml").exists()
        if has_strings and directory.name not in LOCALES:
            raise ConversionError(f"{directory.name} has strings but no Apple localization")
    languages = {}
    for directory, language in LOCALES.items():
        languages[language] = read_locale(res / directory, language)
    check_serbian_script(*languages["sr-Latn"][:2])
    return languages


def read_ios_overrides(path: Path) -> dict:
    """The iOS wording of `path`: Android string key -> its comment and its text per language,
    {"comment": ..., "text": {language: ...}}."""
    try:
        overrides = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise ConversionError(f"{path.name}: {error}") from error
    if not isinstance(overrides, dict):
        raise ConversionError(f"{path.name}: not an object of keys")
    return overrides


def read_ios_additions(path: Path) -> dict:
    """The iOS-only strings of `path`: key -> its comment and its text per language."""
    return read_ios_overrides(path)


def apply_ios_additions(languages, additions: dict) -> dict[str, str]:
    """Adds the iOS-only strings of `additions` to every language of `languages`, in place, and
    returns the comment of each."""
    comments: dict[str, str] = {}
    for key, addition in additions.items():
        where = f"{IOS_ADDITIONS.name}: {key}"
        for language, (strings, plurals, _) in languages.items():
            if key in strings or key in plurals:
                raise ConversionError(f"{where}: Android has this string already ({language})")
        if not isinstance(addition, dict) or set(addition) != {"comment", "text"}:
            raise ConversionError(f"{where}: takes a comment and a text per language only")
        comment, texts = addition["comment"], addition["text"]
        if not isinstance(comment, str) or not comment.strip():
            raise ConversionError(f"{where}: needs a comment")
        if not isinstance(texts, dict) or sorted(texts) != sorted(languages):
            raise ConversionError(f"{where}: needs a text in each of {sorted(languages)}")
        for language, text in texts.items():
            text_where = f"{where} [{language}]"
            if not isinstance(text, str) or not text.strip():
                raise ConversionError(f"{text_where}: empty")
            if "%" in APPLE_SPECIFIER.sub("", text):
                raise ConversionError(f"{text_where}: a % that is not a format specifier")
        for language, text in texts.items():
            languages[language][0][key] = text
        comments[key] = comment
    return comments


def catalog_specifiers(text: str) -> list[str]:
    """The format specifiers of a catalog text, sorted, without %%."""
    return sorted(m.group(0) for m in APPLE_SPECIFIER.finditer(text) if m.group(0) != "%%")


def apply_ios_overrides(languages, overrides: dict) -> dict[str, str]:
    """Lays the iOS wording of `overrides` over the strings of `languages`, in place, and returns
    the comment of each key it rewords."""
    english_strings = languages[SOURCE_LANGUAGE][0]
    comments: dict[str, str] = {}
    for key, override in overrides.items():
        where = f"{IOS_OVERRIDES.name}: {key}"
        if key not in english_strings:
            raise ConversionError(f"{where}: not an Android string")
        if (
            not isinstance(override, dict)
            or not {"comment", "text"} <= set(override) <= {"comment", "text", "drops"}
        ):
            raise ConversionError(
                f"{where}: takes a comment, a text per language and optional drops only"
            )
        comment, texts = override["comment"], override["text"]
        drops = override.get("drops", [])
        if not isinstance(drops, list) or not all(isinstance(drop, str) for drop in drops):
            raise ConversionError(f"{where}: drops is a list of format specifiers")
        if not isinstance(comment, str) or not comment.strip():
            raise ConversionError(f"{where}: needs a comment")
        expected = sorted(
            language for language, (strings, _, _) in languages.items() if key in strings
        )
        if not isinstance(texts, dict) or sorted(texts) != expected:
            raise ConversionError(f"{where}: needs a text in each of {expected}, as Android has")
        for language, text in texts.items():
            text_where = f"{where} [{language}]"
            if not isinstance(text, str) or not text.strip():
                raise ConversionError(f"{text_where}: empty")
            if "%" in APPLE_SPECIFIER.sub("", text):
                raise ConversionError(f"{text_where}: a % that is not a format specifier")
            android = catalog_specifiers(languages[language][0][key])
            for drop in drops:
                if drop not in android:
                    raise ConversionError(f"{text_where}: drops {drop}, which Android's text lacks")
                android.remove(drop)
            if catalog_specifiers(text) != android:
                raise ConversionError(
                    f"{text_where}: takes {catalog_specifiers(text)}, where Android's text takes "
                    f"{android}" + (f" without the dropped {sorted(drops)}" if drops else "")
                )
        for language, text in texts.items():
            languages[language][0][key] = text
        comments[key] = comment
    return comments


def string_unit(value: str) -> dict:
    return {"stringUnit": {"state": "translated", "value": value}}


def catalog_json(entries: dict) -> str:
    catalog = {"sourceLanguage": SOURCE_LANGUAGE, "strings": entries, "version": "1.0"}
    return (
        json.dumps(catalog, ensure_ascii=False, indent=2, separators=(",", " : "), sort_keys=True)
        + "\n"
    )


def localizable_catalog(languages, comments: dict[str, str]) -> str:
    english_strings, english_plurals, untranslatable = languages[SOURCE_LANGUAGE]
    entries = {}
    for key in english_strings:
        localizations = {}
        for language, (strings, _, _) in languages.items():
            if key in strings and (language == SOURCE_LANGUAGE or key not in untranslatable):
                localizations[language] = string_unit(strings[key])
        entries[key] = {"extractionState": "manual", "localizations": localizations}
    for key in english_plurals:
        localizations = {}
        for language, (_, plurals, _) in languages.items():
            if key in plurals and (language == SOURCE_LANGUAGE or key not in untranslatable):
                variants = {category: string_unit(text) for category, text in plurals[key].items()}
                localizations[language] = {"variations": {"plural": variants}}
        entries[key] = {"extractionState": "manual", "localizations": localizations}
    for key in untranslatable:
        entries[key]["shouldTranslate"] = False
    for key, comment in comments.items():
        entries[key]["comment"] = comment
    return catalog_json(entries)


def info_plist_catalog(languages) -> str:
    with INFO_PLIST.open("rb") as file:
        info = plistlib.load(file)
    english_strings = languages[SOURCE_LANGUAGE][0]
    entries = {}
    for key in sorted(k for k in info if k.endswith("UsageDescription")):
        android_key = USAGE_DESCRIPTIONS.get(key)
        if android_key is None:
            entries[key] = {
                "comment": "No Android equivalent yet: needs a translation.",
                "extractionState": "manual",
                "localizations": {SOURCE_LANGUAGE: string_unit(info[key])},
            }
            continue
        if info[key] != english_strings[android_key]:
            raise ConversionError(
                f"App/Info.plist {key} must read as Android {android_key}: "
                f"{english_strings[android_key]!r}"
            )
        entries[key] = {
            "comment": f"The Android string {android_key}.",
            "extractionState": "manual",
            "localizations": {
                language: string_unit(strings[android_key])
                for language, (strings, _, _) in languages.items()
                if android_key in strings
            },
        }
    missing = set(USAGE_DESCRIPTIONS) - set(entries)
    if missing:
        raise ConversionError(f"App/Info.plist lacks {sorted(missing)}")
    return catalog_json(entries)


def swift_case(key: str) -> str:
    parts = key.split("_")
    name = parts[0] + "".join(part[:1].upper() + part[1:] for part in parts[1:])
    if not re.fullmatch(r"[a-z][A-Za-z0-9]*", name):
        raise ConversionError(f"{key}: not a Swift identifier as {name}")
    return name


def swift_enum(name: str, summary: str, keys: list[str]) -> list[str]:
    lines = [f"/// {summary}", f"public enum {name}: String, CaseIterable, Sendable {{"]
    seen: dict[str, str] = {}
    for key in keys:
        case = swift_case(key)
        if case in seen:
            raise ConversionError(f"{key} and {seen[case]} are both {case}")
        seen[case] = key
        line = f'  case {case} = "{key}"'
        if len(line) > SWIFT_LINE_LIMIT:
            lines += [f"  case {case} =", f'    "{key}"']
        else:
            lines.append(line)
    lines.append("}")
    return lines


def keys_swift(languages) -> str:
    english_strings, english_plurals, _ = languages[SOURCE_LANGUAGE]
    lines = [
        "// Generated by scripts/l10n/android_to_xcstrings.py from the nyx-android string resources.",
        "// Do not edit: change the Android resources and run the script.",
        "",
    ]
    lines += swift_enum(
        "L10nKey",
        "A string of `Localizable.xcstrings`, named after its Android string resource.",
        sorted(english_strings),
    )
    lines.append("")
    lines += swift_enum(
        "L10nPluralKey",
        "A plural of `Localizable.xcstrings`, named after its Android plurals resource.",
        sorted(english_plurals),
    )
    return "\n".join(lines) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--android",
        type=Path,
        default=REPO.parent / "nyx-android",
        help="the nyx-android checkout (default: ../nyx-android)",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="write nothing; exit 1 when a generated file is stale",
    )
    args = parser.parse_args()

    res = args.android / "app/src/main/res"
    if not (res / "values").is_dir():
        print(f"error: no Android resources at {res}", file=sys.stderr)
        return 2
    try:
        languages = read_android(res)
        comments = apply_ios_overrides(languages, read_ios_overrides(IOS_OVERRIDES))
        comments.update(apply_ios_additions(languages, read_ios_additions(IOS_ADDITIONS)))
        outputs = {
            CATALOG: localizable_catalog(languages, comments),
            KEYS_SWIFT: keys_swift(languages),
            INFO_PLIST_CATALOG: info_plist_catalog(languages),
        }
    except ConversionError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2

    stale = [
        path
        for path, content in outputs.items()
        if not path.exists() or path.read_text(encoding="utf-8") != content
    ]
    if args.check:
        for path in stale:
            print(f"stale: {path.relative_to(REPO)}", file=sys.stderr)
        if stale:
            print("run scripts/l10n/android_to_xcstrings.py to regenerate", file=sys.stderr)
            return 1
        return 0
    for path in stale:
        path.write_text(outputs[path], encoding="utf-8")
        print(f"wrote {path.relative_to(REPO)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
