import NyxL10n
import SwiftUI

/// The search field of the Chats and Whistles tabs: a back arrow and a
/// `GlassTextField` with a magnifying glass, 60 points tall.
///
/// The field takes the focus, raising the keyboard, while `isActive`. The back arrow lowers the
/// keyboard and calls `onBack`; the keyboard's Search key lowers it. Each edit goes to
/// `onQueryChange` as it is typed: Android's `SearchBar` does not debounce, its callers do.
public struct SearchBar: View {
  @Environment(\.nyxTheme) private var theme
  /// The height of the bar, 60 dp, inside which `padding(horizontal = 20.dp, vertical = 8.dp)`.
  static let height: CGFloat = .ui(60)

  let query: String
  let onQueryChange: (String) -> Void
  let onBack: (() -> Void)?
  let placeholder: String?
  let isActive: Bool
  let horizontalPadding: CGFloat
  @FocusState private var isFocused: Bool

  /// `placeholder` nil shows "Search conversations" (`search_conversations`).
  public init(
    query: String,
    onQueryChange: @escaping (String) -> Void,
    onBack: (() -> Void)?,
    placeholder: String? = nil,
    isActive: Bool = true,
    horizontalPadding: CGFloat = NyxDimensions.contentPaddingHorizontal
  ) {
    self.query = query
    self.onQueryChange = onQueryChange
    self.onBack = onBack
    self.placeholder = placeholder
    self.isActive = isActive
    self.horizontalPadding = horizontalPadding
  }

  public var body: some View {
    HStack(spacing: .ui(12)) {
      if let onBack {
        NyxIconButton(size: NyxDimensions.iconSizeMedium) {
          isFocused = false
          onBack()
        } label: {
          NyxIconView(
            icon: .chevronLeft,
            size: NyxDimensions.iconSizeMedium,
            label: L10n.string(.contentDescBack)
          )
          .foregroundStyle(theme.colors.content)
        }
      }
      field
    }
    .padding(.horizontal, horizontalPadding)
    .padding(.vertical, .ui(8))
    .frame(maxWidth: .infinity, minHeight: Self.height)
    .onAppear { isFocused = isActive }
    .onChange(of: isActive) { _, active in
      if active {
        isFocused = true
      }
    }
  }

  private var field: some View {
    // The field is where the secret code is typed on the chat list, so the keyboard learns
    // nothing from it, whichever list the bar is on
    GlassTextField(
      placeholder: placeholder ?? L10n.string(.searchConversations),
      text: Binding(get: { query }, set: { onQueryChange($0) }),
      showsSearchIcon: true,
      capitalization: .never,
      autocorrects: false,
      blocksKeyboards: true,
      submitLabel: .search,
      focus: $isFocused)
  }
}

/// `SearchBar`, active, with the default placeholder (`SearchHeader`).
public struct SearchHeader: View {
  let query: String
  let onQueryChange: (String) -> Void
  let onBack: () -> Void
  let placeholder: String?

  public init(
    query: String,
    onQueryChange: @escaping (String) -> Void,
    onBack: @escaping () -> Void,
    placeholder: String? = nil
  ) {
    self.query = query
    self.onQueryChange = onQueryChange
    self.onBack = onBack
    self.placeholder = placeholder
  }

  public var body: some View {
    SearchBar(
      query: query, onQueryChange: onQueryChange, onBack: onBack, placeholder: placeholder,
      isActive: true)
  }
}

/// What a search with no results shows (`SearchEmptyState`): a large magnifying glass, "No
/// results found" and "No conversations found for `query`".
public struct SearchEmptyState: View {
  @Environment(\.nyxTheme) private var theme
  let query: String

  public init(query: String) {
    self.query = query
  }

  public var body: some View {
    VStack(spacing: NyxDimensions.emptyStateSpacing) {
      NyxIconView(icon: .search, size: NyxDimensions.iconSizeLarge)
        .foregroundStyle(theme.colors.contentHint)
      Text(L10n.string(.searchNoResultsTitle))
        .nyxTextStyle(ComponentTextStyles.searchEmptyTitle)
        .foregroundStyle(theme.colors.content)
      Text(L10n.string(.searchNoResultsSubtitle, query))
        .nyxTextStyle(ComponentTextStyles.searchEmptySubtitle)
        .foregroundStyle(theme.colors.contentSecondary)
    }
    .frame(maxWidth: .infinity)
    .padding(NyxDimensions.emptyStatePadding)
  }
}

/// What a chat filter with no chat in it says: the title of `SearchEmptyState` over `title`.
public struct FilterEmptyState: View {
  @Environment(\.nyxTheme) private var theme
  let title: String

  public init(title: String) {
    self.title = title
  }

  public var body: some View {
    Text(title)
      .nyxTextStyle(ComponentTextStyles.searchEmptyTitle)
      .foregroundStyle(theme.colors.content)
      .multilineTextAlignment(.center)
      .padding(NyxDimensions.emptyStatePadding)
      .frame(maxWidth: .infinity)
  }
}

#Preview("SearchBar") {
  VStack {
    SearchHeader(query: "", onQueryChange: { _ in }, onBack: {})
    SearchBar(query: "Ana", onQueryChange: { _ in }, onBack: {}, isActive: false)
    SearchEmptyState(query: "Ana")
  }
  .frame(maxHeight: .infinity, alignment: .top)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
