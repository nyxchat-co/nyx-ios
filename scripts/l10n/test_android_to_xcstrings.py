"""Tests of android_to_xcstrings.py on resource files of its own, and of the iOS wording it lays
over the Android strings.

Usage: python3 -m unittest discover -s scripts/l10n
"""

from __future__ import annotations

import json
import plistlib
import tempfile
import unittest
from pathlib import Path

from android_to_xcstrings import (
    CATALOG,
    INFO_PLIST,
    INFO_PLIST_CATALOG,
    IOS_ADDITIONS,
    IOS_OVERRIDES,
    LOCALES,
    ConversionError,
    apply_ios_additions,
    apply_ios_overrides,
    read_ios_additions,
    read_ios_overrides,
    read_locale,
)


def plurals_of(*items: str) -> dict[str, dict[str, str]]:
    """The English plurals read from a plurals.xml with one plural of `items`."""
    with tempfile.TemporaryDirectory() as directory:
        Path(directory, "plurals.xml").write_text(
            '<resources><plurals name="sample">' + "".join(items) + "</plurals></resources>",
            encoding="utf-8",
        )
        return read_locale(Path(directory), "en")[1]


def read_strings(resources: str) -> dict[str, str]:
    """The English strings read from a strings.xml holding `resources`."""
    with tempfile.TemporaryDirectory() as directory:
        Path(directory, "strings.xml").write_text(
            f"<resources>{resources}</resources>", encoding="utf-8"
        )
        return read_locale(Path(directory), "en")[0]


class AndroidOnlyKeyTests(unittest.TestCase):
    def test_android_only_keys_and_prefixes_are_left_out(self) -> None:
        names = (
            "update_store_link",
            "tor_for_all_enable_notifications_unifiedpush",
            "settings_background_delivery_title",
            "settings_privacy_background_delivery",
            "wake_stay_connected_title",
        )
        for name in names:
            with self.subTest(name):
                strings = read_strings(
                    f'<string name="{name}">Android only</string>'
                    '<string name="update_required_action">Update</string>'
                )
                self.assertEqual(strings, {"update_required_action": "Update"})

    def test_element_without_a_name_stops_the_script(self) -> None:
        with self.assertRaisesRegex(ConversionError, "has no name"):
            read_strings("<string>Orphan</string>")


class PluralSpecifierTests(unittest.TestCase):
    def test_count_converts_to_lld(self) -> None:
        plurals = plurals_of(
            '<item quantity="one">One message</item>',
            '<item quantity="other">%d messages, 100%%</item>',
        )
        self.assertEqual(plurals["sample"], {"one": "One message", "other": "%lld messages, 100%%"})

    def test_indexed_count_converts_to_lld(self) -> None:
        plurals = plurals_of('<item quantity="other">%1$d days</item>')
        self.assertEqual(plurals["sample"], {"one": "%1$lld days", "other": "%1$lld days"})

    def test_other_arguments_stop_the_script(self) -> None:
        for text in ("%s messages", "%1$s messages", "%2$d days", "%d of %s", "%1$d in %2$s"):
            with self.subTest(text=text), self.assertRaisesRegex(ConversionError, "count only"):
                plurals_of(f'<item quantity="other">{text}</item>')


def android_languages() -> dict:
    """The Android strings of two languages, as read_android returns them: one string with two
    arguments and one without."""
    return {
        "en": ({"sample": "Restarts for %1$@ and %2$@", "other": "Other"}, {}, set()),
        "de": ({"sample": "Startet neu für %2$@ und %1$@", "other": "Andere"}, {}, set()),
    }


def override(**texts: str) -> dict:
    return {"comment": "iOS wording.", "text": texts}


class IosOverrideTests(unittest.TestCase):
    def test_override_replaces_each_language_and_keeps_the_others(self) -> None:
        languages = android_languages()
        comments = apply_ios_overrides(
            languages,
            {"sample": override(en="Applies %1$@ and %2$@ at once", de="Wendet %2$@, %1$@ an")},
        )
        self.assertEqual(comments, {"sample": "iOS wording."})
        self.assertEqual(languages["en"][0]["sample"], "Applies %1$@ and %2$@ at once")
        self.assertEqual(languages["de"][0]["sample"], "Wendet %2$@, %1$@ an")
        self.assertEqual(languages["en"][0]["other"], "Other")

    def test_override_may_drop_the_specifiers_it_names_and_only_those(self) -> None:
        # iOS has no calls, so its text takes two of the three texts Android's takes
        def three() -> dict:
            return {
                "en": ({"sample": "A %1$@ %2$@ %3$@"}, {}, set()),
                "de": ({"sample": "B %1$@ %2$@ %3$@"}, {}, set()),
            }

        def dropping(en: str) -> dict:
            return {"sample": {**override(en=en, de="Y %1$@ %2$@"), "drops": ["%3$@"]}}

        languages = three()
        comments = apply_ios_overrides(languages, dropping("X %1$@ %2$@"))
        self.assertEqual(comments, {"sample": "iOS wording."})
        self.assertEqual(languages["en"][0]["sample"], "X %1$@ %2$@")
        for text in ("X %1$@", "X %1$@ %2$@ %3$@"):
            with self.subTest(text=text), self.assertRaisesRegex(ConversionError, "takes"):
                apply_ios_overrides(three(), dropping(text))

    def test_dropping_a_specifier_android_lacks_stops_the_script(self) -> None:
        with self.assertRaisesRegex(ConversionError, "drops"):
            apply_ios_overrides(
                android_languages(),
                {
                    "sample": {
                        **override(en="%1$@", de="%1$@"),
                        "drops": ["%2$@", "%3$@"],
                    }
                },
            )

    def test_key_android_lacks_stops_the_script(self) -> None:
        with self.assertRaisesRegex(ConversionError, "not an Android string"):
            apply_ios_overrides(android_languages(), {"gone": override(en="A", de="B")})

    def test_missing_or_extra_language_stops_the_script(self) -> None:
        for texts in ({"en": "%1$@ %2$@"}, {"en": "%1$@ %2$@", "de": "%1$@ %2$@", "fr": "x"}):
            with self.subTest(texts=texts), self.assertRaisesRegex(ConversionError, "a text in"):
                apply_ios_overrides(android_languages(), {"sample": override(**texts)})

    def test_other_specifiers_stop_the_script(self) -> None:
        for text in ("Only %1$@", "%1$@ and %2$lld", "%1$@, %2$@ and %3$@", "%1$s and %2$s"):
            with self.subTest(text=text), self.assertRaises(ConversionError):
                apply_ios_overrides(
                    android_languages(), {"sample": override(en=text, de="%1$@ %2$@")}
                )

    def test_stray_percent_stops_the_script(self) -> None:
        with self.assertRaisesRegex(ConversionError, "not a format specifier"):
            apply_ios_overrides(
                android_languages(), {"sample": override(en="100% %1$@ %2$@", de="%1$@ %2$@")}
            )

    def test_override_without_comment_stops_the_script(self) -> None:
        with self.assertRaisesRegex(ConversionError, "comment"):
            apply_ios_overrides(
                android_languages(),
                {"sample": {"comment": " ", "text": {"en": "%1$@ %2$@", "de": "%1$@ %2$@"}}},
            )


def addition(**texts: str) -> dict:
    return {"comment": "iOS only.", "text": texts}


class IosAdditionTests(unittest.TestCase):
    def test_addition_gives_every_language_the_new_string_and_keeps_the_others(self) -> None:
        languages = android_languages()
        comments = apply_ios_additions(
            languages, {"fresh": addition(en="Open Nyx", de="Öffnen Sie Nyx")}
        )
        self.assertEqual(comments, {"fresh": "iOS only."})
        self.assertEqual(languages["en"][0]["fresh"], "Open Nyx")
        self.assertEqual(languages["de"][0]["fresh"], "Öffnen Sie Nyx")
        self.assertEqual(languages["en"][0]["sample"], "Restarts for %1$@ and %2$@")

    def test_key_android_has_stops_the_script(self) -> None:
        with self.assertRaisesRegex(ConversionError, "Android has this string"):
            apply_ios_additions(android_languages(), {"other": addition(en="A", de="B")})

    def test_missing_or_extra_language_stops_the_script(self) -> None:
        for texts in ({"en": "A"}, {"en": "A", "de": "B", "fr": "C"}):
            with self.subTest(texts=texts), self.assertRaisesRegex(ConversionError, "a text in"):
                apply_ios_additions(android_languages(), {"fresh": addition(**texts)})

    def test_stray_percent_and_empty_text_stop_the_script(self) -> None:
        with self.assertRaisesRegex(ConversionError, "not a format specifier"):
            apply_ios_additions(android_languages(), {"fresh": addition(en="100% sure", de="B")})
        with self.assertRaisesRegex(ConversionError, "empty"):
            apply_ios_additions(android_languages(), {"fresh": addition(en=" ", de="B")})

    def test_addition_without_comment_stops_the_script(self) -> None:
        with self.assertRaisesRegex(ConversionError, "comment"):
            apply_ios_additions(
                android_languages(), {"fresh": {"comment": "", "text": {"en": "A", "de": "B"}}}
            )

    def test_committed_catalog_carries_the_additions(self) -> None:
        strings = json.loads(CATALOG.read_text(encoding="utf-8"))["strings"]
        for key, entry in read_ios_additions(IOS_ADDITIONS).items():
            with self.subTest(key=key):
                self.assertEqual(strings[key]["comment"], entry["comment"])
                values = {
                    language: localization["stringUnit"]["value"]
                    for language, localization in strings[key]["localizations"].items()
                }
                self.assertEqual(values, entry["text"])
                self.assertEqual(sorted(values), sorted(LOCALES.values()))


class IosWordingTests(unittest.TestCase):
    """The iOS wording of ios_overrides.json, and the committed catalog that carries it."""

    # The texts whose Android wording names Google's push service, Google Play services, Android
    # settings or system settings paths, a restart, a quit, a fingerprint sensor or a rooted device.
    REWORDED = {
        "clear_app_data_message",
        "login_touch_fingerprint_instruction",
        "modal_account_locked_message",
        "security_msg_app_changed",
        "security_msg_emulator",
        "security_msg_phone_blocked",
        "security_msg_phone_rooted",
        "security_msg_test_build",
        "security_title_emulator",
        "security_title_phone_rooted",
        "settings_privacy_allow_full_screen_description",
        "settings_privacy_allow_notifications_description",
        "storage_auto_delete_description",
    }

    def setUp(self) -> None:
        self.overrides = read_ios_overrides(IOS_OVERRIDES)

    def test_rewords_the_android_only_settings_copy(self) -> None:
        self.assertLessEqual(self.REWORDED, set(self.overrides))

    def test_names_neither_android_nor_a_google_service(self) -> None:
        for key, entry in self.overrides.items():
            self.assertEqual(sorted(entry["text"]), sorted(LOCALES.values()), key)
            for language, text in entry["text"].items():
                with self.subTest(key=key, language=language):
                    self.assertNotIn("Android", text)
                    self.assertNotIn("Google", text)

    # What each language calls a jailbreak and what Android's texts call root
    JAILBREAK = {
        "ja": "脱獄", "ko": "탈옥", "ru": "джейлбрейк", "zh-Hans": "越狱",
        "ar": "جيلبريك", "fa": "جیلبریک",
    }
    ROOT_WORDS = ("root", "Root", "рут", "ルート", "루트", "루팅", "روت")

    def test_says_a_device_is_jailbroken_not_rooted(self) -> None:
        for key in (
            "security_msg_phone_blocked",
            "security_msg_phone_rooted",
            "security_title_phone_rooted",
        ):
            for language, text in self.overrides[key]["text"].items():
                with self.subTest(key=key, language=language):
                    self.assertIn(self.JAILBREAK.get(language, "jailbr"), text.casefold())
                    for word in self.ROOT_WORDS:
                        self.assertNotIn(word, text)

    def test_security_warnings_name_the_app_store_and_the_simulator(self) -> None:
        for key in ("security_msg_app_changed", "security_msg_test_build"):
            for language, text in self.overrides[key]["text"].items():
                with self.subTest(key=key, language=language):
                    self.assertIn("App Store", text)
                    self.assertNotIn("nyxchat.co", text)
        self.assertEqual(
            self.overrides["security_title_emulator"]["text"]["en"], "Nyx is running on a simulator"
        )
        self.assertNotIn("에뮬레이터", self.overrides["security_msg_emulator"]["text"]["ko"])

    def test_lockout_message_does_not_say_the_app_closes(self) -> None:
        for language, text in self.overrides["modal_account_locked_message"]["text"].items():
            with self.subTest(language=language):
                self.assertNotIn("\n", text)
                self.assertEqual(text.count("%@"), 1)

    def test_biometric_instruction_names_face_id_and_touch_id(self) -> None:
        for language, text in self.overrides["login_touch_fingerprint_instruction"]["text"].items():
            with self.subTest(language=language):
                self.assertIn("Face ID", text)
                self.assertIn("Touch ID", text)

    # What each language calls a button: the login screen's one "button" is Use PIN instead, and
    # the instruction means the fingerprint icon below it
    BUTTON_WORDS = {
        "de": "Taste", "en": "button", "es": "botón", "fr": "bouton", "it": "pulsante",
        "ja": "ボタン", "ko": "버튼", "pt": "botão", "ru": "кнопк", "sr-Latn": "dugme",
        "zh-Hans": "按钮", "ar": "زر", "fa": "دکمه",
    }

    def test_biometric_instruction_names_the_icon_not_a_button(self) -> None:
        for language, text in self.overrides["login_touch_fingerprint_instruction"]["text"].items():
            with self.subTest(language=language):
                self.assertNotIn(self.BUTTON_WORDS[language], text.casefold())

    def test_full_screen_description_points_to_no_setting(self) -> None:
        settings_words = ("Settings", "Einstellungen", "Ajustes", "Réglages", "Impostazioni",
                          "設定", "설정", "настройках", "podešavanjima", "设置")
        for language, text in self.overrides["settings_privacy_allow_full_screen_description"]["text"].items():
            with self.subTest(language=language):
                for word in settings_words:
                    self.assertNotIn(word, text)

    def test_keyboard_and_screen_lock_copy_is_for_iOS(self) -> None:
        keyboard = self.overrides["settings_privacy_incognito_keyboard_description"]["text"]
        lock = self.overrides["settings_security_no_screen_lock_description"]["text"]
        self.assertIn("another app", keyboard["en"])
        self.assertNotIn("autocorrect", keyboard["en"])
        self.assertIn("passcode", lock["en"])
        self.assertNotIn("pattern", lock["en"])

    def test_english_wording(self) -> None:
        def english(key: str) -> str:
            return self.overrides[key]["text"]["en"]

        self.assertEqual(
            english("settings_privacy_allow_notifications_description"),
            "Notifications are off for Nyx, so it cannot tell you when a message arrives. Allow "
            "them in iOS Settings.",
        )
        self.assertEqual(
            english("clear_app_data_message"),
            "Nyx could not erase the old data on this phone. Delete Nyx from this phone, then "
            "install it again.",
        )
        self.assertEqual(
            english("modal_account_locked_message"),
            "The app has been locked due to too many incorrect passcode attempts. Try again in "
            "%@.",
        )
        self.assertEqual(
            english("login_touch_fingerprint_instruction"),
            "Tap the icon at the bottom\nto unlock with Face ID or Touch ID.",
        )
        self.assertEqual(
            english("settings_privacy_allow_full_screen_description"),
            "Whether an incoming call fills the screen while your phone is locked is up to iOS.",
        )
        self.assertEqual(
            english("security_msg_phone_rooted"),
            "On a jailbroken phone, other apps could read your messages in Nyx.",
        )
        self.assertEqual(
            english("security_msg_app_changed"),
            "Someone has changed this app. Delete it and install Nyx again from the App Store.",
        )

    def test_committed_catalog_carries_the_ios_wording(self) -> None:
        strings = json.loads(CATALOG.read_text(encoding="utf-8"))["strings"]
        for key, entry in self.overrides.items():
            with self.subTest(key=key):
                self.assertEqual(strings[key]["comment"], entry["comment"])
                values = {
                    language: localization["stringUnit"]["value"]
                    for language, localization in strings[key]["localizations"].items()
                }
                self.assertEqual(values, entry["text"])


class UsageDescriptionTests(unittest.TestCase):
    """The usage descriptions of App/Info.plist, which Android has no text for."""

    def descriptions(self) -> dict[str, str]:
        with INFO_PLIST.open("rb") as file:
            info = plistlib.load(file)
        return {key: text for key, text in info.items() if key.endswith("UsageDescription")}

    def test_every_description_is_in_every_language(self) -> None:
        strings = json.loads(INFO_PLIST_CATALOG.read_text(encoding="utf-8"))["strings"]
        languages = set(next(iter(read_ios_additions(IOS_ADDITIONS).values()))["text"])
        for key, english in self.descriptions().items():
            with self.subTest(key=key):
                localizations = strings[key]["localizations"]
                texts = {name: text["stringUnit"]["value"] for name, text in localizations.items()}
                self.assertEqual(set(texts), languages)
                self.assertEqual(texts["en"], english)
                self.assertEqual(len(set(texts.values())), len(languages))

    def test_local_network_description_names_both_uses_and_nothing_of_android(self) -> None:
        text = self.descriptions()["NSLocalNetworkUsageDescription"]
        self.assertIn("send your account", text)
        self.assertIn("receive it", text)
        for word in ("Android", "Google", "Bonjour"):
            self.assertNotIn(word, text)

    def test_catalog_holds_every_usage_description_of_the_plist(self) -> None:
        strings = json.loads(INFO_PLIST_CATALOG.read_text(encoding="utf-8"))["strings"]
        self.assertEqual(sorted(strings), sorted(self.descriptions()))


if __name__ == "__main__":
    unittest.main()
