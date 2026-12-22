import NyxDomain
import NyxL10n
import SwiftUI

/// The language picker, a bottom sheet with a search field over the list of languages: the port
/// of nyx-android's `ui/welcome/components/LanguageSelectionModal.kt`, which the welcome screen and
/// Settings both show.
///
/// The languages come as `Option`s, the values of the domain's `Language`, which both screens
/// build with `options(_:)`, and the search rule as `matches`: Kotlin's
/// `contains(ignoreCase = true)`, which both screens pass as NyxDomain's
/// `KotlinText.containsIgnoringCase`. The search keeps the languages whose name `matches` the
/// query. A tap on a language passes its code to `onLanguageSelected`.
public struct LanguageSelectionModal: View {
  @Environment(\.nyxTheme) private var theme
  /// One language of the list.
  public struct Option: Sendable, Hashable {
    /// The language code, such as `en`.
    public let code: String
    /// The language's own name for itself, such as `English`.
    public let displayName: String
    /// Whether it is the app's language.
    public let isSelected: Bool

    public init(code: String, displayName: String, isSelected: Bool) {
      self.code = code
      self.displayName = displayName
      self.isSelected = isSelected
    }
  }

  /// Whether a language's name matches the search query: `(name, query)`.
  public typealias Matcher = @Sendable (_ name: String, _ query: String) -> Bool

  let languages: [Option]
  let matches: Matcher
  let onLanguageSelected: (String) -> Void
  let onDismiss: () -> Void

  @State private var searchQuery = ""

  public init(
    languages: [Option],
    matches: @escaping Matcher,
    onLanguageSelected: @escaping (String) -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.languages = languages
    self.matches = matches
    self.onLanguageSelected = onLanguageSelected
    self.onDismiss = onDismiss
  }

  /// The domain's `languages` as the picker lists them, in order.
  public static func options(_ languages: [Language]) -> [Option] {
    languages.map {
      Option(code: $0.code, displayName: $0.displayName, isSelected: $0.isSelected)
    }
  }

  /// The languages whose name `matches` `query`, in order; all of them for an empty query, which
  /// is never matched.
  public static func filter(_ languages: [Option], query: String, matches: Matcher) -> [Option] {
    if query.isEmpty { return languages }
    return languages.filter { matches($0.displayName, query) }
  }

  public var body: some View {
    BottomSheetModal(
      title: L10n.string(.settingsLanguageLabel), onDismiss: onDismiss, scrolls: false
    ) {
      searchField

      Spacer()
        .frame(height: .ui(12))

      // The list takes the height it needs, and scrolls when the sheet cannot give it that much.
      ViewThatFits(in: .vertical) {
        languageList
        ScrollView(.vertical) {
          languageList
        }
      }
    }
  }

  private var searchField: some View {
    GlassTextField(
      placeholder: L10n.string(.searchLanguages), text: $searchQuery, showsSearchIcon: true,
      capitalization: .never, autocorrects: false, submitLabel: .search)
  }

  private var languageList: some View {
    VStack(spacing: .ui(4)) {
      ForEach(Self.filter(languages, query: searchQuery, matches: matches), id: \.code) {
        language in
        LanguageItem(language: language) {
          onLanguageSelected(language.code)
        }
      }
    }
    .frame(maxWidth: .infinity)
    // Android's `selectableGroup()`: the rows are one group of choices.
    .accessibilityElement(children: .contain)
  }
}

/// One language of the list: its name, and the mark that shows whether it is the app's language.
struct LanguageItem: View {
  @Environment(\.nyxTheme) private var theme
  static let nameStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(16),
    letterSpacing: .ui(-0.8))
  /// The height of the row inside its padding, 40 points.
  static let height: CGFloat = .ui(40)
  /// The corners of the selected row's background, 11 points.
  static let cornerRadius: CGFloat = .ui(11)

  let language: LanguageSelectionModal.Option
  let onClick: () -> Void

  var body: some View {
    // The press layer covers the padded row, where Android's `selectable` sits, before the
    // background.
    Button(action: onClick) {
      HStack(spacing: 0) {
        Text(language.displayName)
          .nyxTextStyle(Self.nameStyle)
          .foregroundStyle(
            language.isSelected ? theme.colors.content : theme.colors.contentSecondary)
        Spacer(minLength: 0)
        SelectionMark(selected: language.isSelected)
      }
      .frame(height: Self.height)
      .padding(.horizontal, .ui(12))
      .padding(.vertical, language.isSelected ? 4 : 0)
      .background(
        language.isSelected ? theme.colors.content.copy(alpha: 0.05) : ComposeColors.transparent,
        in: RoundedRectangle(cornerRadius: Self.cornerRadius)
      )
    }
    .buttonStyle(NyxPressStyle())
    // Android's `selectable(role = Role.RadioButton)`: the selected row has the selected trait,
    // which VoiceOver says. The tick is the only selection cue on screen, so the other rows say
    // theirs in words, as Android's `stateDescription` does; the selected one does not say it
    // twice.
    .accessibilityElement(children: .combine)
    .accessibilityLabel(language.displayName)
    .accessibilityAddTraits(Self.accessibilityTraits(isSelected: language.isSelected))
    .accessibilityValue(Self.accessibilityValue(isSelected: language.isSelected))
  }

  /// The traits a row adds: the selected trait while it is the app's language.
  static func accessibilityTraits(isSelected: Bool) -> AccessibilityTraits {
    isSelected ? [.isButton, .isSelected] : [.isButton]
  }

  /// What a row says of its state beyond its traits: "Not selected" for a row that is not the
  /// app's language, nothing for the selected one, whose trait says it.
  static func accessibilityValue(isSelected: Bool) -> String {
    isSelected ? "" : L10n.string(.contentDescMemberNotSelected)
  }
}

#Preview("LanguageSelectionModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    LanguageSelectionModal(
      languages: [
        .init(code: "sr", displayName: "Srpski", isSelected: false),
        .init(code: "ru", displayName: "Русский", isSelected: false),
        .init(code: "en", displayName: "English", isSelected: true),
        .init(code: "es", displayName: "Español", isSelected: false),
        .init(code: "fr", displayName: "Français", isSelected: false),
        .init(code: "de", displayName: "Deutsch", isSelected: false),
        .init(code: "it", displayName: "Italiano", isSelected: false),
        .init(code: "pt", displayName: "Português", isSelected: false),
        .init(code: "zh", displayName: "中文", isSelected: false),
        .init(code: "ja", displayName: "日本語", isSelected: false),
        .init(code: "ko", displayName: "한국어", isSelected: false),
      ],
      // A stand-in for the preview: the screens pass NyxDomain's `KotlinText.containsIgnoringCase`.
      matches: { name, query in name.localizedCaseInsensitiveContains(query) },
      onLanguageSelected: { _ in },
      onDismiss: {}
    )
  }
  .nyxTheme()
}
