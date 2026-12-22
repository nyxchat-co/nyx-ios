import CoreGraphics

extension NyxTextStyle {
  /// This style with the attributes a Compose `Text` sets itself replaced, as Compose merges a
  /// `Text`'s own `fontFamily`, `fontWeight`, `fontSize`, `lineHeight` and `letterSpacing` into
  /// its style and keeps the style's value for each one it leaves out.
  public func merging(
    fontFamily: NyxFontFamily? = nil,
    fontWeight: NyxFontWeight? = nil,
    fontSize: CGFloat? = nil,
    lineHeight: CGFloat? = nil,
    letterSpacing: CGFloat? = nil
  ) -> NyxTextStyle {
    NyxTextStyle(
      fontFamily: fontFamily ?? self.fontFamily,
      fontWeight: fontWeight ?? self.fontWeight,
      fontSize: fontSize ?? self.fontSize,
      lineHeight: lineHeight ?? self.lineHeight,
      letterSpacing: letterSpacing ?? self.letterSpacing,
      dynamicTypeStyle: dynamicTypeStyle
    )
  }

  /// Compose's `TextStyle(...)` with only the given attributes: what it leaves out is Compose's
  /// default, the system font (`FontFamily.Default`) at normal weight and 14 points, no letter
  /// spacing, and the font's own line height, which a line height of 0 gives `nyxTextStyle(_:)`.
  public static func compose(
    fontFamily: NyxFontFamily = .systemDefault,
    fontWeight: NyxFontWeight = .normal,
    fontSize: CGFloat = .ui(14),
    lineHeight: CGFloat = 0,
    letterSpacing: CGFloat = 0
  ) -> NyxTextStyle {
    NyxTextStyle(
      fontFamily: fontFamily,
      fontWeight: fontWeight,
      fontSize: fontSize,
      lineHeight: lineHeight,
      letterSpacing: letterSpacing
    )
  }
}

/// The text styles of the components, each the style Compose resolves for the `Text` of its
/// Kotlin source.
///
/// A Material 3 `Text` given no `style` takes `LocalTextStyle`, which `MaterialTheme` sets to
/// `typography.bodyLarge` (`Type.kt`: Inter 16/24) and a Material `Button` or `TextButton` to
/// `typography.labelLarge` for its content, and merges its own attributes into it, so a `Text`
/// that sets only a size keeps Inter and the 24 point line. A `Text` given a `TextStyle(...)`
/// takes that style alone.
enum ComponentTextStyles {
  /// `LocalTextStyle` outside a button.
  static let ambient = NyxTypography.ambient
  /// `LocalTextStyle` inside a Material `Button` or `TextButton`.
  static let buttonAmbient = NyxTypography.labelLarge

  /// An unselected `FilterButton`'s text, which sets no letter spacing.
  static let filterUnselected = ambient.merging(
    fontFamily: .bricolageGrotesque,
    fontWeight: .normal,
    fontSize: .ui(16)
  )
  /// A digit key of `PinKeyboard`.
  static let pinKey = ambient.merging(
    fontFamily: .bricolageGrotesque,
    fontWeight: .light,
    fontSize: .ui(28),
    letterSpacing: .ui(-1.4)
  )
  /// A dot of `PinIndicators`.
  static let pinDot = ambient.merging(fontWeight: .normal, fontSize: .ui(32))
  /// The title of `BottomSheetModal`.
  static let sheetTitle = ambient.merging(
    fontFamily: .bricolageGrotesque,
    fontWeight: .normal,
    fontSize: .ui(16),
    letterSpacing: .ui(-0.8)
  )
  /// The title of `InfoModal`.
  static let modalTitle = ambient.merging(
    fontFamily: .inter, fontWeight: .medium, fontSize: .ui(18))
  /// The message of `InfoModal` and `DeleteConfirmationModal`.
  static let modalMessage = ambient.merging(
    fontFamily: .inter,
    fontWeight: .normal,
    fontSize: .ui(16),
    lineHeight: .ui(24)
  )
  /// The note under the "also delete" checkbox of `DeleteConfirmationModal`: 14 sp, 20 sp lines.
  static let alsoDeleteNote = ambient.merging(
    fontFamily: .inter,
    fontWeight: .normal,
    fontSize: .ui(14),
    lineHeight: .ui(20)
  )
  /// The secondary `TextButton` of `InfoModal`: 16 sp, medium.
  static let infoModalSecondary = buttonAmbient.merging(fontWeight: .medium, fontSize: .ui(16))
  /// The Cancel and Delete buttons of `DeleteConfirmationModal`.
  static let deleteButton = ambient.merging(
    fontFamily: .bricolageGrotesque,
    fontWeight: .medium,
    fontSize: .ui(20),
    letterSpacing: .ui(-1)
  )
  /// The text of the banners.
  static let banner = ambient.merging(
    fontFamily: .bricolageGrotesque,
    fontWeight: .normal,
    fontSize: .ui(14)
  )
  /// The title of `SearchEmptyState`.
  static let searchEmptyTitle = ambient.merging(
    fontFamily: .bricolageGrotesque,
    fontWeight: .normal,
    fontSize: .ui(18)
  )
  /// The subtitle of `SearchEmptyState`.
  static let searchEmptySubtitle = ambient.merging(
    fontFamily: .inter,
    fontWeight: .normal,
    fontSize: .ui(14)
  )
  /// The count of `BadgeCount`.
  static let badge = ambient.merging(
    fontFamily: .bricolageGrotesque,
    fontWeight: .normal,
    fontSize: .ui(12),
    lineHeight: .ui(12)
  )
  /// The initials of a generated `AvatarImage` of `size` points: 0.4 of the size, as Kotlin's
  /// `(size.value * 0.4f).sp` in single precision.
  static func avatarInitials(size: CGFloat) -> NyxTextStyle {
    ambient.merging(
      fontFamily: .bricolageGrotesque,
      fontWeight: .medium,
      fontSize: CGFloat(Float(size) * 0.4)
    )
  }
  /// A person's or a conversation's name in a row: `ChatItem`, `ContactItem` and the header of
  /// `ChatMenuModal`.
  static let rowName = ambient.merging(
    fontFamily: .bricolageGrotesque,
    fontWeight: .normal,
    fontSize: NyxTypography.titleMedium.fontSize,
    letterSpacing: .ui(-0.8)
  )
  /// The last message of `ChatItem`.
  static let chatItemPreview = ambient.merging(
    fontFamily: .inter,
    fontWeight: .light,
    fontSize: NyxTypography.bodyMedium.fontSize
  )
  /// The time of `ChatItem`.
  static let chatItemTime = ambient.merging(
    fontFamily: .inter, fontWeight: .light, fontSize: NyxTypography.bodySmall.fontSize)
  /// The muted line under the name in `ChatMenuModal`.
  static let chatMenuStatus = ambient.merging(
    fontFamily: .inter,
    fontWeight: .normal,
    fontSize: .ui(12)
  )
  /// The label of a `ChatMenuItem`.
  static let chatMenuLabel = ambient.merging(
    fontFamily: .inter,
    fontWeight: .normal,
    fontSize: .ui(16)
  )
  /// `StatusChip`, from `WhistleStatusChip.kt`.
  static let statusChip = NyxTypography.bodySmall
  /// The initials of `OrgLogo`.
  static let orgInitials = NyxTypography.titleMedium
  /// A person's name in `PeopleSearchResult`.
  static let peopleSearchName = ambient.merging(
    fontFamily: .bricolageGrotesque,
    fontWeight: .normal,
    fontSize: NyxTypography.titleMedium.fontSize,
    lineHeight: NyxTypography.titleMedium.lineHeight,
    letterSpacing: .ui(-0.8)
  )
  /// The "Recent" title of `RecentContactsSection`.
  static let recentContactsTitle = ambient.merging(
    fontFamily: .inter,
    fontWeight: .light,
    fontSize: .ui(14),
    lineHeight: .ui(16)
  )
  /// The conversation's name in `MessageSearchResultItem`.
  static let messageSearchName = ambient.merging(
    fontFamily: .inter,
    fontWeight: .semiBold,
    fontSize: .ui(16)
  )
  /// The time of `MessageSearchResultItem`.
  static let messageSearchTime = ambient.merging(fontFamily: .inter, fontSize: .ui(12))
  /// The snippet of `MessageSearchResultItem`, whose match is bold.
  static let messageSearchSnippet = ambient.merging(fontFamily: .inter, fontSize: .ui(14))
  /// The group's initials in `CreateGroupModal`.
  static let createGroupInitials = ambient.merging(
    fontFamily: .bricolageGrotesque,
    fontWeight: .normal,
    fontSize: .ui(30),
    letterSpacing: .ui(-1.5)
  )
  /// The group name's field and its placeholder, a `TextStyle(...)` of their own.
  static let createGroupField = NyxTextStyle.compose(
    fontFamily: .bricolageGrotesque,
    fontWeight: .normal,
    fontSize: .ui(16),
    letterSpacing: .ui(-0.8)
  )
  /// "Create a group".
  static let createGroupTitle = ambient.merging(
    fontFamily: .bricolageGrotesque,
    fontWeight: .normal,
    fontSize: .ui(24),
    letterSpacing: .ui(-1.2)
  )
  /// What a group is, under the title.
  static let createGroupSubtitle = ambient.merging(
    fontFamily: .inter,
    fontWeight: .normal,
    fontSize: .ui(16)
  )
  /// The error of the last try.
  static let createGroupError = ambient.merging(
    fontFamily: .inter,
    fontWeight: .normal,
    fontSize: .ui(14)
  )

  /// Every fixed style with its name, for the tests.
  static let all: [(name: String, style: NyxTextStyle)] = [
    ("filterUnselected", filterUnselected),
    ("pinKey", pinKey),
    ("pinDot", pinDot),
    ("sheetTitle", sheetTitle),
    ("modalTitle", modalTitle),
    ("modalMessage", modalMessage),
    ("infoModalSecondary", infoModalSecondary),
    ("deleteButton", deleteButton),
    ("banner", banner),
    ("searchEmptyTitle", searchEmptyTitle),
    ("searchEmptySubtitle", searchEmptySubtitle),
    ("badge", badge),
    ("avatarInitials", avatarInitials(size: NyxDimensions.avatarSizeListItem)),
    ("rowName", rowName),
    ("chatItemPreview", chatItemPreview),
    ("chatItemTime", chatItemTime),
    ("chatMenuStatus", chatMenuStatus),
    ("chatMenuLabel", chatMenuLabel),
    ("statusChip", statusChip),
    ("orgInitials", orgInitials),
    ("peopleSearchName", peopleSearchName),
    ("recentContactsTitle", recentContactsTitle),
    ("messageSearchName", messageSearchName),
    ("messageSearchTime", messageSearchTime),
    ("messageSearchSnippet", messageSearchSnippet),
    ("createGroupInitials", createGroupInitials),
    ("createGroupField", createGroupField),
    ("createGroupTitle", createGroupTitle),
    ("createGroupSubtitle", createGroupSubtitle),
    ("createGroupError", createGroupError),
  ]
}

extension NyxTypography {
  /// `LocalTextStyle` outside a button: Inter 16/24. iOS sets `bodyLarge` at 17/26, but a style
  /// that merges its own size into the ambient one keeps Android's 24 point line.
  public static let ambient = bodyLarge.merging(lineHeight: .ui(24))
}
