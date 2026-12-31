import NyxDomain

/// The accessibility identifiers of the controls a UI test cannot address any other way:
/// nyx-android's `ui/NyxTestTags.kt`, with its values, which `NyxUITests` finds the controls by.
///
/// As on Android, only a control whose spoken label is localized, or whose glyph is ambiguous,
/// gets one here. The UI tests find everything else by its text or its label, which keeps them
/// honest about what a user perceives.
public enum NyxTestTags {
  /// The round button that opens the new-conversation chooser on the Chats tab.
  public static let newConversationFab = "fab_new_conversation"

  /// The round button that starts a new whistle on the Whistles tab.
  public static let newWhistleFab = "fab_new_whistle"

  /// The send button of the chat composer, there only while the draft is not blank.
  public static let sendMessageFab = "fab_send_message"

  /// The backspace key of the PIN keypad.
  public static let pinKeyBackspace = "pin_key_backspace"

  /// The Face ID or Touch ID key of the PIN keypad, under Android's name for its fingerprint key.
  public static let pinKeyBiometry = "pin_key_fingerprint"

  /// The search field of the organisation directory, whose placeholder is localized.
  public static let orgDirectorySearch = "org_directory_search"

  /// The organisation list itself, for scrolling.
  public static let orgDirectoryList = "org_directory_list"

  /// "Start a whistle" on the organisation detail screen.
  public static let orgDetailStartWhistle = "org_detail_start_whistle"

  /// The first-message field of the start-a-whistle form.
  public static let startWhistleMessage = "start_whistle_message"

  /// The send button of the start-a-whistle form.
  public static let startWhistleSend = "start_whistle_send"

  /// The field a transfer code is pasted into on the new phone's transfer screen, in a debug build
  /// only: the simulator has no camera. Not in nyx-android's `NyxTestTags`.
  public static let transferPasteCode = "transfer_paste_code"

  /// The button that takes the pasted transfer code, in a debug build only. Not in nyx-android's
  /// `NyxTestTags`.
  public static let transferUseCode = "transfer_use_code"

  /// One of the three cards of the palette choice, onboarding and Settings alike.
  public static func themeCard(_ mode: ThemeMode) -> String {
    "theme_card_\(mode.rawValue.lowercased())"
  }

  /// A digit key of the PIN keypad, `pin_key_7` for 7.
  public static func pinKey(_ digit: String) -> String { "pin_key_\(digit)" }
}
