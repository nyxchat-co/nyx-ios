import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// "Share to": the conversations a share can go into, nyx-android's `ShareTargetScreen`. The
/// arrow of the search bar is the screen's back: it leaves a selection first, then drops the share.
///
/// The screen keeps the first view model it is given and starts it as it first appears. Its events
/// go to `onEvent`, the composition root's navigation.
public struct ShareTargetScreen: View {
  @State private var viewModel: ShareTargetViewModel
  private let noteTitle = L10n.string(.noteToSelfTitle)
  private let onEvent: (ShareTargetEvent) -> Void

  public init(viewModel: ShareTargetViewModel, onEvent: @escaping (ShareTargetEvent) -> Void) {
    _viewModel = State(initialValue: viewModel)
    self.onEvent = onEvent
  }

  public var body: some View {
    ShareTargetContent(
      state: viewModel.state,
      onQueryChange: viewModel.onQueryChanged,
      onTargetClick: viewModel.onTargetClicked,
      onCancel: viewModel.onCancel,
      onTargetSelect: viewModel.onTargetSelected,
      onTextChange: viewModel.onTextChanged,
      onSend: viewModel.onSend
    )
    .conversationSelectionDialogs(viewModel.selection)
    .onAppear { viewModel.onAppear() }
    .onChange(of: noteTitle, initial: true) { viewModel.onNoteTitleChanged(noteTitle) }
    .task { await viewModel.followShare() }
    .task {
      for await event in viewModel.events {
        onEvent(event)
      }
    }
  }
}

/// The list and its states.
struct ShareTargetContent: View {
  @Environment(\.nyxTheme) private var theme
  let state: ShareTargetUiState
  let onQueryChange: (String) -> Void
  let onTargetClick: (String) -> Void
  let onCancel: () -> Void
  var onTargetSelect: (String) -> Void = { _ in }
  var onTextChange: (String) -> Void = { _ in }
  var onSend: () -> Void = {}

  /// What the screen shows under its title: the branches of Android's `when`, in its order.
  enum Path: Hashable {
    case loading
    case searchEmpty
    case noTargets
    case targets

    init(_ state: ShareTargetUiState) {
      self =
        if state.isLoading {
          .loading
        } else if state.targets.isEmpty && !KotlinText.isBlank(state.query) {
          .searchEmpty
        } else if state.targets.isEmpty {
          .noTargets
        } else {
          .targets
        }
    }
  }

  /// One line of the list.
  enum Entry: Identifiable, Hashable {
    case note(Conversation)
    case target(Conversation)
    case whistlesHeading

    var id: String {
      switch self {
      case .note: "note-to-self"
      // Prefixed, so a conversation id a peer chose never equals the note's or the heading's key
      case .target(let conversation): "chat-\(conversation.id)"
      case .whistlesHeading: "whistles-heading"
      }
    }
  }

  /// The lines of the list: the note to self, the chats, then, when there are whistles, their
  /// heading and them.
  static func entries(_ targets: ShareTargets) -> [Entry] {
    var entries = targets.note.map { [Entry.note($0)] } ?? []
    entries += targets.chats.map(Entry.target)
    if !targets.whistles.isEmpty {
      entries.append(.whistlesHeading)
      entries += targets.whistles.map(Entry.target)
    }
    return entries
  }

  var body: some View {
    VStack(spacing: 0) {
      // The arrow of the bar is this screen's back; not focused, so the keyboard stays down until
      // asked for
      SearchBar(
        query: state.query, onQueryChange: onQueryChange, onBack: onCancel, isActive: false)
      Text(L10n.string(.shareTargetTitle))
        .nyxTextStyleInLineBox(ShareTextStyles.title)
        .foregroundStyle(theme.colors.content)
        .accessibilityAddTraits(.isHeader)
        .padding(.horizontal, NyxDimensions.screenPaddingHorizontal)
        .padding(.vertical, NyxDimensions.spacingSmall)
        .frame(maxWidth: .infinity, alignment: .leading)

      Group {
        switch Path(state) {
        case .loading:
          ProgressView()
            .progressViewStyle(.circular)
            .controlSize(.large)
            .tint(theme.colors.content.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .searchEmpty:
          SearchEmptyState(query: state.query)
        case .noTargets:
          NoTargets()
        case .targets:
          ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
              ForEach(Self.entries(state.targets)) { entry in
                switch entry {
                case .note(let conversation), .target(let conversation):
                  row(conversation)
                case .whistlesHeading:
                  Text(L10n.string(.navWhistles))
                    .nyxTextStyleInLineBox(ShareTextStyles.heading)
                    .foregroundStyle(
                      theme.colors.content.copy(alpha: ShareTextStyles.subtitleAlpha)
                    )
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, NyxDimensions.screenPaddingHorizontal)
                    .padding(.vertical, NyxDimensions.spacingSmall)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
              }
            }
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .bottomActionBar(isVisible: state.isSelecting) { sendToSelected }
    .background(theme.colors.background.color.ignoresSafeArea())
  }

  /// The text that goes with the share and the button for the chats picked: it sends to several,
  /// and opens a lone one.
  @ViewBuilder
  private var sendToSelected: some View {
    let count = state.selectedIds.count
    GlassTextField(
      placeholder: L10n.string(.forwardCommentHint),
      text: Binding(get: { state.text }, set: { onTextChange($0) }),
      error: state.error.map { L10n.string($0) },
      axis: .vertical, lineLimit: Self.textMaxLines, blocksKeyboards: true)
    GlassButton(
      count == 1
        ? L10n.string(.contactExistsOpenChat) : L10n.plural(.forwardSendTo, count: count),
      size: .large, fillsWidth: true, enabled: !state.isSending, fitsOneLine: true,
      action: onSend)
  }

  private static let textMaxLines = 3

  /// A row that takes no tap, dimmed as a member who cannot be picked.
  private static let unavailableAlpha = 0.5

  /// A chat of the picker. A long press picks it, and so does VoiceOver's "Select". A whistle
  /// thread takes a share only alone: it is never picked, and while others are it takes no tap.
  private func row(_ conversation: Conversation) -> some View {
    let picks = conversation.type != .whistle
    let selected = state.isSelected(conversation)
    let unavailable = state.isSelecting && !picks
    let selectable = !selected && state.selectedIds.count < ForwardRules.maxTargets
    return ChatItem(
      ChatItemModel(conversation: conversation),
      searchQuery: state.query,
      isSelected: selected,
      onTap: { onTargetClick(conversation.id) },
      onLongPress: picks ? { onTargetSelect(conversation.id) } : nil,
      longPressActionLabel: selectable ? .shareTargetSelect : nil
    )
    .opacity(unavailable ? Self.unavailableAlpha : 1)
    .disabled(unavailable)
  }
}

/// No conversation can take a share yet: a new install, or every conversation still pending.
struct NoTargets: View {
  @Environment(\.nyxTheme) private var theme
  var body: some View {
    VStack(spacing: NyxDimensions.spacingMedium) {
      NyxIconView(icon: .share, size: NyxDimensions.iconSizeLarge)
        .foregroundStyle(theme.colors.content.copy(alpha: ShareTextStyles.iconAlpha))
      Text(L10n.string(.shareTargetEmptyTitle))
        .nyxTextStyleInLineBox(ShareTextStyles.emptyTitle)
        .foregroundStyle(theme.colors.content)
        .multilineTextAlignment(.center)
      Text(L10n.string(.shareTargetEmptySubtitle))
        .nyxTextStyleInLineBox(ShareTextStyles.emptySubtitle)
        .foregroundStyle(theme.colors.content.copy(alpha: ShareTextStyles.subtitleAlpha))
        .multilineTextAlignment(.center)
    }
    .padding(NyxDimensions.paddingXLarge)
    .frame(maxWidth: .infinity)
  }
}

/// The text styles of the screen, each the style Compose resolves for the `Text` of
/// `ShareTargetScreen.kt`: a `Text` given no `style` takes `bodyLarge` (Inter 16/24) and merges its
/// own attributes into it, so each keeps the 24 point line.
enum ShareTextStyles {
  /// The title: Bricolage Grotesque 24 sp, -1.2 sp.
  static let title = ChatsTextStyles.compactTitle
  /// The whistles heading: Inter Medium 14 sp.
  static let heading = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .medium, fontSize: .ui(14))
  /// The empty state's title: Bricolage Grotesque 18 sp.
  static let emptyTitle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontSize: .ui(18))
  /// The empty state's subtitle: Inter 14 sp.
  static let subtitle = NyxTypography.ambient.merging(fontFamily: .inter, fontSize: .ui(14))
  static let emptySubtitle = subtitle

  /// The alpha of the heading and of the empty subtitle.
  static let subtitleAlpha: Float = 0.75
  /// The alpha of the empty state's icon.
  static let iconAlpha: Float = 0.5
}
