import NyxDesignSystem
import NyxL10n
import SwiftUI

/// The header while the conversation is being searched: a way out, the query field and a clear
/// button: nyx-android's `ChatSearchHeader`. It takes the place of the conversation header rather
/// than sitting under it, so the field has the room a title would have had.
///
/// The field takes focus and raises the keyboard when it first appears. While `blocksKeyboards` is
/// set, the keyboards of other apps are refused for as long as the header is on screen: in a
/// whistle, or a chat that is incognito, the query is text of the conversation, and the composer,
/// which holds the same block, is not on screen while the thread is searched.
struct ChatSearchHeader: View {
  @Environment(\.nyxTheme) private var theme
  /// Android's `KeyboardOptions` for the field set the Search action and `autoCorrectEnabled =
  /// false`, and leave the capitalisation at none, so a query is typed as it is searched.
  static let autocapitalization = TextInputAutocapitalization.never

  let query: String
  let blocksKeyboards: Bool
  let onQueryChange: @MainActor (String) -> Void
  let onClose: () -> Void

  @FocusState private var isFocused: Bool

  var body: some View {
    HStack(spacing: .ui(12)) {
      NyxIconButton(size: NyxDimensions.minTouchTarget, action: onClose) {
        NyxIconView(icon: .chevronLeft, label: L10n.string(.chatSearchClose))
          .foregroundStyle(theme.colors.content)
          .flipsForRightToLeftLayoutDirection(true)
      }

      GlassTextField(
        placeholder: L10n.string(.chatSearchPlaceholder),
        text: Binding(get: { query }, set: { onQueryChange($0) }),
        label: L10n.string(.chatSearchFieldDescription),
        capitalization: Self.autocapitalization,
        autocorrects: false,
        blocksKeyboards: blocksKeyboards,
        submitLabel: .search,
        focus: $isFocused)

      if !query.isEmpty {
        NyxIconButton(size: NyxDimensions.minTouchTarget, action: { onQueryChange("") }) {
          NyxIconView(icon: .x, label: L10n.string(.chatSearchClear))
            .foregroundStyle(theme.colors.content)
        }
      }
    }
    .padding(.horizontal, .ui(20))
    .padding(.vertical, .ui(10))
    .task { isFocused = true }
  }
}

/// What the search bar says about the matches: "N of M" while there are some, "No results" once a
/// query has been searched and found nothing, and nothing before that.
func chatSearchStatusText(position: Int, total: Int, noResults: Bool) -> String {
  if noResults { return L10n.string(.chatSearchNoResults) }
  if total > 0 { return L10n.string(.chatSearchPosition, position, total) }
  return ""
}

/// The bar that stands where the composer does while searching: the position among the matches and
/// the arrows between them: nyx-android's `ChatSearchNavigationBar`. Up goes to the next older
/// match, down to the next newer one.
///
/// The glass is the caller's, so the bar reads as the surface the composer is.
struct ChatSearchNavigationBar: View {
  @Environment(\.nyxTheme) private var theme
  /// Inter Regular 14.
  static let statusStyle = NyxTextStyle.compose(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(14))

  /// The alpha of an arrow that cannot be used.
  static let disabledArrowAlpha: Float = 0.3

  let position: Int
  let total: Int
  let noResults: Bool
  let canGoOlder: Bool
  let canGoNewer: Bool
  let onOlder: () -> Void
  let onNewer: () -> Void

  var body: some View {
    HStack(spacing: 0) {
      Text(chatSearchStatusText(position: position, total: total, noResults: noResults))
        .nyxTextStyle(Self.statusStyle)
        .foregroundStyle(theme.colors.content)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)

      arrow(
        icon: .chevronUp, enabled: canGoOlder, label: .chatSearchPrevious,
        action: onOlder)
      arrow(
        icon: .chevronDown, enabled: canGoNewer, label: .chatSearchNext,
        action: onNewer)
    }
    .padding(.horizontal, NyxDimensions.paddingMedium)
    .frame(minHeight: NyxDimensions.minTouchTarget)
    .glassFill(in: RoundedRectangle(cornerRadius: .ui(50), style: .circular))
    // Typing changes the count under a user who is looking at the field, not at this text
    .onChange(of: chatSearchStatusText(position: position, total: total, noResults: noResults)) {
      _, text in
      if !text.isEmpty { PoliteAnnouncement.post(text) }
    }
  }

  private func arrow(
    icon: NyxIcon, enabled: Bool, label: L10nKey, action: @escaping () -> Void
  ) -> some View {
    NyxIconButton(size: NyxDimensions.minTouchTarget, enabled: enabled, action: action) {
      NyxIconView(icon: icon, size: .ui(28), label: L10n.string(label))
        .foregroundStyle(
          theme.colors.content.copy(alpha: enabled ? 1 : Self.disabledArrowAlpha))
    }
  }
}

extension ChatSearchHeader {
  /// The header of a conversation being searched: the query, the keyboards its state refuses, and
  /// the view model's handlers.
  @MainActor
  init(viewModel: ChatViewModel) {
    self.init(
      query: viewModel.state.searchQuery,
      blocksKeyboards: ComposerKeyboard.asksIncognito(viewModel.state),
      onQueryChange: viewModel.onSearchQueryChanged, onClose: viewModel.onSearchClosed)
  }
}

extension ChatSearchNavigationBar {
  /// The bar of a conversation being searched: the position among the matches, one-based, the
  /// arrows its state allows, and the view model's steps.
  @MainActor
  init(viewModel: ChatViewModel) {
    let state = viewModel.state
    self.init(
      position: state.searchIndex + 1, total: state.searchMatchIds.count,
      noResults: state.searchHasNoResults, canGoOlder: state.canSearchOlder,
      canGoNewer: state.canSearchNewer, onOlder: viewModel.onSearchOlder,
      onNewer: viewModel.onSearchNewer)
  }
}
