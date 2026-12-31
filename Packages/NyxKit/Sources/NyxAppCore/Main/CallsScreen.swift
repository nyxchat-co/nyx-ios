import FeatureChat
import NyxCallProtocol
import NyxDesignSystem
import NyxDomain
import NyxL10n
import Observation
import SwiftUI

/// The rows of the Calls tab picked for a delete: a long press picks the first, a tap toggles, and
/// picking the last one off leaves selection.
struct CallSelection: Equatable {
  private(set) var ids: Set<String> = []

  var isSelecting: Bool { !ids.isEmpty }

  mutating func toggle(_ id: String) {
    if ids.remove(id) == nil { ids.insert(id) }
  }

  /// Drops the picked rows that left the log.
  mutating func keep(in rows: [CallLogRow]) {
    ids.formIntersection(rows.map(\.id))
  }

  mutating func exit() {
    ids = []
  }
}

/// The question a dialog of the Calls tab asks.
enum CallsConfirmation {
  case deleteSelected
  case clearLog
}

/// The Calls tab's view model: the call log, newest first, and the rows picked in it.
@MainActor
@Observable
public final class CallsViewModel: BaseViewModel {
  public private(set) var rows: [CallLogRow] = []
  private(set) var selection = CallSelection()
  private(set) var confirmation: CallsConfirmation?
  private(set) var notice: String?
  private let calls: (any CallsFacade)?
  let ipCall = CallIpPrompt()

  /// `globalErrorHandler` is the app's, which Android injects into every view model.
  public init(calls: (any CallsFacade)? = nil, globalErrorHandler: (any ErrorHandler)? = nil) {
    self.calls = calls
    super.init(logCategory: .app, globalErrorHandler: globalErrorHandler)
  }

  func observe() async {
    guard let calls else { return }
    for await next in calls.observeLog() {
      rows = next
      selection.keep(in: next)
      if !selection.isSelecting && confirmation == .deleteSelected { confirmation = nil }
    }
  }

  func toggle(_ row: CallLogRow) { selection.toggle(row.id) }
  func exitSelection() { selection.exit() }
  func askDeleteSelected() { confirmation = .deleteSelected }
  func askClearLog() { confirmation = .clearLog }
  func dismissConfirmation() { confirmation = nil }

  func confirm() {
    guard let calls, let asked = confirmation else { return }
    confirmation = nil
    switch asked {
    case .deleteSelected:
      let ids = Array(selection.ids)
      selection.exit()
      launchWithErrorHandling { try await calls.deleteCalls(callIDs: ids) }
    case .clearLog:
      launchWithErrorHandling { try await calls.clearLog() }
    }
  }

  /// Calls the contact of `row` back, with `media` whatever the logged call had.
  func callBack(_ row: CallLogRow, media: Set<CallMedia>) {
    guard let calls else { return }
    launchWithErrorHandling { [self] in
      notice = await calls.place(
        conversationID: row.entry.conversationID, media: media, ipCall: ipCall)
    }
  }

  func confirmIpCall() {
    guard let calls else { return }
    launchWithErrorHandling { [self] in await ipCall.confirm(calls: calls) }
  }

  func dismissNotice() { notice = nil }
}

extension CallsFacade {
  /// Places the call when it can be placed now, otherwise returns why it can not, for the person.
  @MainActor
  func place(
    conversationID: String, media: Set<CallMedia>, ipCall: CallIpPrompt
  ) async
    -> String?
  {
    var availability = CallAvailability.notCallable
    for await next in observeCallable(conversationID: conversationID) {
      availability = next
      break
    }
    switch availability {
    case .available:
      await start(conversationID: conversationID, media: media)
      return nil
    case .ipWarning:
      ipCall.ask(conversationID: conversationID, media: media)
      return nil
    case .busy: return L10n.string(.callBusy)
    case .notOffered, .notCallable: return nil
    }
  }
}

/// The Calls tab: its title and the call log, with the empty state laid out as
/// the empty Whistles tab: a phone, a title and what the tab is for.
struct CallsScreen: View {
  @Environment(\.nyxTheme) private var theme
  @Environment(\.dynamicTypeSize) private var textSize
  /// "Coming soon" and what is coming: the empty Whistles tab's styles, Bricolage Grotesque 24 sp
  /// tracked -1.2 and Inter 16 sp.
  static let comingSoonTitleStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(24),
    letterSpacing: .ui(-1.2))
  static let comingSoonSubtitleStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(16))
  /// The phone's side, as the empty Whistles tab's glyph.
  static let iconSize: CGFloat = .ui(40)

  @State private var viewModel: CallsViewModel
  @State private var showsMenu = false
  /// The height of the tab bar this content draws behind.
  let bottomContentPadding: CGFloat

  let onOpenCallInfo: (String) -> Void
  let onModalStateChanged: (Bool) -> Void
  let onSelectionChanged: (Bool) -> Void

  init(
    viewModel: CallsViewModel, bottomContentPadding: CGFloat = NyxDimensions.bottomNavHeight,
    onOpenCallInfo: @escaping (String) -> Void = { _ in },
    onModalStateChanged: @escaping (Bool) -> Void = { _ in },
    onSelectionChanged: @escaping (Bool) -> Void = { _ in }
  ) {
    self.onOpenCallInfo = onOpenCallInfo
    self.onModalStateChanged = onModalStateChanged
    self.onSelectionChanged = onSelectionChanged
    _viewModel = State(initialValue: viewModel)
    self.bottomContentPadding = bottomContentPadding
  }

  var body: some View {
    let isModalUp =
      showsMenu || viewModel.confirmation != nil || viewModel.ipCall.pending != nil
    ZStack {
      TabHeaderScaffold(
        title: L10n.string(.callsTitle),
        titleColor: theme.colors.content,
        background: theme.colors.background,
        isSelecting: viewModel.selection.isSelecting
      ) {
        headerButton
      } selection: {
        selectionBar
      } content: {
        if viewModel.rows.isEmpty { empty.belowTabHeader() } else { log }
      }
      .modalBlur(isModalUp)
      overlays
    }
    .task { await viewModel.observe() }
    .alert(
      viewModel.notice ?? "",
      isPresented: Binding(
        get: { viewModel.notice != nil }, set: { if !$0 { viewModel.dismissNotice() } })
    ) {}
    .onChange(of: isModalUp, initial: true) { _, isUp in onModalStateChanged(isUp) }
    .onChange(of: viewModel.selection.isSelecting, initial: true) { _, isSelecting in
      onSelectionChanged(isSelecting)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.colors.background.color.ignoresSafeArea())
  }

  @ViewBuilder private var headerButton: some View {
    if viewModel.rows.isEmpty {
      NyxIconButtonSpace()
    } else {
      NyxIconButton(action: openMenu) {
        NyxIconView(
          icon: .dotsVertical, size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.chatMoreOptions)
        )
        .foregroundStyle(theme.colors.content)
      }
    }
  }

  private var selectionBar: some View {
    SelectionTitleBar(
      title: L10n.plural(.callsSelectedCount, count: viewModel.selection.ids.count),
      onExit: viewModel.exitSelection
    ) {
      NyxIconButton(action: viewModel.askDeleteSelected) {
        NyxIconView(
          icon: .trash, size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.chatMenuActionDelete)
        )
        .foregroundStyle(theme.colors.content)
      }
    }
  }

  private func openMenu() { showsMenu = true }
  private func closeMenu() { showsMenu = false }

  @ViewBuilder private var overlays: some View {
    if showsMenu {
      BottomSheetModal(title: "", onDismiss: closeMenu) {
        ChatMenuItem(label: L10n.string(.callsClearLog), icon: .trash) {
          showsMenu = false
          viewModel.askClearLog()
        }
      }
    }
    if viewModel.ipCall.pending != nil {
      GroupConfirmationModal(
        texts: .callIp, onConfirm: viewModel.confirmIpCall,
        onDismiss: viewModel.ipCall.cancel)
    }
    if let confirmation = viewModel.confirmation {
      GroupConfirmationModal(
        texts: Self.texts(confirmation, count: viewModel.selection.ids.count),
        onConfirm: viewModel.confirm, onDismiss: viewModel.dismissConfirmation)
    }
  }

  static func texts(_ confirmation: CallsConfirmation, count: Int) -> GroupConfirmationTexts {
    switch confirmation {
    case .deleteSelected:
      GroupConfirmationTexts(
        title: L10n.plural(.callsDeleteSelectedConfirm, count: count), body: "",
        cancel: L10n.string(.buttonCancel), confirm: L10n.string(.chatMenuActionDelete))
    case .clearLog:
      GroupConfirmationTexts(
        title: L10n.string(.callsClearLogConfirmTitle),
        body: L10n.string(.callsClearLogConfirmBody),
        cancel: L10n.string(.buttonCancel), confirm: L10n.string(.chatMenuActionDelete))
    }
  }

  private var empty: some View {
    VStack(spacing: NyxDimensions.emptyStateSpacing) {
      NyxIconView(icon: .phoneOff, size: Self.iconSize)
        .foregroundStyle(theme.colors.content)
        .accessibilityHidden(true)

      Text(L10n.string(.callEmptyTitle))
        .nyxTextStyleInLineBox(Self.comingSoonTitleStyle)
        .foregroundStyle(theme.colors.content)
        .multilineTextAlignment(.center)

      Text(L10n.string(.callEmptySubtitle))
        .nyxTextStyleInLineBox(Self.comingSoonSubtitleStyle)
        .foregroundStyle(theme.colors.content.copy(alpha: WhistleDefaults.secondaryAlpha))
        .multilineTextAlignment(.center)
    }
    .padding(NyxDimensions.emptyStatePadding)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }

  private var log: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(viewModel.rows) { logRow($0) }
      }
      .padding(.bottom, bottomContentPadding)
      .reportsTabScroll()
    }
    .underTabHeader()
  }

  private func logRow(_ row: CallLogRow) -> some View {
    let isSelected = viewModel.selection.ids.contains(row.id)
    let isSelecting = viewModel.selection.isSelecting
    return HStack(spacing: 0) {
      HStack(spacing: .ui(12)) {
        AvatarImage(
          name: row.displayName, seed: row.entry.conversationID, picture: row.picture,
          size: .ui(48), cornerRadius: .ui(16),
          contentDescription: nil)
        VStack(alignment: .leading, spacing: .ui(2)) {
          Text(row.displayName)
            .nyxTextStyle(Self.comingSoonSubtitleStyle)
            .foregroundStyle(theme.colors.content)
            .lineLimit(1)
          HStack(spacing: .ui(4)) {
            NyxIconView(
              icon: NyxIcon.call(outcome: row.entry.outcome, direction: row.entry.direction),
              size: .ui(20)
            )
            Text(Self.outcomeText(row.entry))
              .nyxTextStyle(Self.detailStyle)
              .lineLimit(2)
            if row.entry.media.contains(.video) {
              NyxIconView(icon: .video, size: .ui(16))
            }
          }
          .foregroundStyle(theme.colors.contentSecondary)
          // At the accessibility text sizes the time would take the name's room beside it
          if textSize.isAccessibilitySize { time(row) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The name and the line under it give way, not the time
        if !textSize.isAccessibilitySize { time(row).fixedSize() }
      }
      .padding(.leading, .ui(20))
      .padding(.vertical, .ui(10))
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
      .onTapGesture { tapped(row, isSelecting: isSelecting) }
      .onLongPressGesture(minimumDuration: Self.longPressSeconds) { viewModel.toggle(row) }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Self.accessibilityLabel(row))
      .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
      .accessibilityAction(.default) { tapped(row, isSelecting: isSelecting) }
      .accessibilityAction(named: L10n.string(.callsSelectAction)) { viewModel.toggle(row) }

      trailing(row, isSelected: isSelected, isSelecting: isSelecting)
    }
    .background {
      if isSelected {
        Rectangle().fill(theme.colors.content.copy(alpha: Self.selectedRowAlpha))
      }
    }
  }

  private func time(_ row: CallLogRow) -> some View {
    Text(ChatItemModel.timeText(Date(timeIntervalSince1970: Double(row.entry.createdAt) / 1_000)))
      .nyxTextStyle(Self.detailStyle)
      .foregroundStyle(theme.colors.contentSecondary)
      .lineLimit(1)
  }

  private func tapped(_ row: CallLogRow, isSelecting: Bool) {
    if isSelecting { viewModel.toggle(row) } else { onOpenCallInfo(row.entry.conversationID) }
  }

  /// As wide as the two buttons in every row, so the times stay in one column.
  @ViewBuilder
  private func trailing(_ row: CallLogRow, isSelected: Bool, isSelecting: Bool) -> some View {
    if !isSelecting && row.isCallable {
      HStack(spacing: 0) {
        callButton(row, media: [.audio], icon: .phone, label: .callVoiceCall)
        callButton(row, media: [.audio, .video], icon: .video, label: .callVideoCall)
      }
      .padding(.trailing, .ui(6))
    } else {
      // With no buttons this end of the row is the row's
      HStack(spacing: 0) {
        if isSelected {
          GlowCheckmark()
            .frame(width: Self.callBackSize)
        }
      }
      .frame(width: 2 * Self.callBackSize, alignment: .trailing)
      .padding(.trailing, .ui(6))
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
      .onTapGesture { tapped(row, isSelecting: isSelecting) }
      .onLongPressGesture(minimumDuration: Self.longPressSeconds) { viewModel.toggle(row) }
      // VoiceOver has the row beside it
      .accessibilityHidden(true)
      .accessibilityIdentifier("call_row_end")
    }
  }

  private func callButton(
    _ row: CallLogRow, media: Set<CallMedia>, icon: NyxIcon, label: L10nKey
  ) -> some View {
    NyxIconButton(
      size: Self.callBackSize, action: { viewModel.callBack(row, media: media) },
      label: {
        NyxIconView(icon: icon, size: NyxDimensions.iconSizeMedium, label: L10n.string(label))
          .foregroundStyle(theme.colors.contentSecondary)
      })
  }

  /// The row as VoiceOver reads it: who, how the call went, when and for how long.
  static func accessibilityLabel(_ row: CallLogRow) -> String {
    let entry = row.entry
    let time = ChatItemModel.timeText(Date(timeIntervalSince1970: Double(entry.createdAt) / 1_000))
    return [row.displayName, CallInfoLog.label(entry), time, CallInfoLog.duration(entry)]
      .compactMap { $0 }.joined(separator: ", ")
  }

  static let callBackSize: CGFloat = .ui(44)
  static let selectedRowAlpha: Float = 0.08
  static let longPressSeconds = 0.4

  static let detailStyle = NyxTextStyle.compose(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(13))

  /// "Missed call", "Declined", or who placed the call.
  static func outcomeText(_ entry: CallLogEntry) -> String {
    L10n.string(entry.outcome.logKey(direction: entry.direction))
  }
}

#Preview("CallsScreen") {
  CallsScreen(viewModel: CallsViewModel())
    .nyxTheme()
}
