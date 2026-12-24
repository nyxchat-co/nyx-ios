import FeatureChat
import NyxCallProtocol
import NyxDesignSystem
import NyxDomain
import NyxL10n
import Observation
import SwiftUI

/// What the call info screen shows of a contact's calls.
enum CallInfoLog {
  /// The calls of one day, under the day's label: Today, Yesterday, the weekday or the date.
  struct Day: Equatable, Identifiable {
    let label: String
    let entries: [CallLogEntry]

    var id: String { label }
  }

  /// `entries`, newest first, in runs of the same day.
  static func days(
    _ entries: [CallLogEntry], now: Date = Date(), locale: Locale = L10n.locale,
    timeZone: TimeZone = .current
  ) -> [Day] {
    var days: [Day] = []
    for entry in entries {
      let label = floatingDateLabel(
        timestamp: entry.createdAt, now: Int64(now.timeIntervalSince1970 * 1_000),
        timeZone: timeZone, locale: locale
      ).label
      if let last = days.last, last.label == label {
        days[days.count - 1] = Day(label: label, entries: last.entries + [entry])
      } else {
        days.append(Day(label: label, entries: [entry]))
      }
    }
    return days
  }

  /// How long a call that connected talked, as `m:ss`, or `h:mm:ss` from the hour.
  static func duration(_ entry: CallLogEntry) -> String? {
    guard let connected = entry.connectedAt, let ended = entry.endedAt, ended >= connected else {
      return nil
    }
    let seconds = Int((ended - connected) / 1_000)
    let (hours, minutes) = (seconds / 3_600, seconds / 60 % 60)
    return hours > 0
      ? String(format: "%d:%02d:%02d", hours, minutes, seconds % 60)
      : String(format: "%d:%02d", minutes, seconds % 60)
  }

  /// How a call went, with ", video call" after a video call.
  static func label(_ entry: CallLogEntry) -> String {
    let outcome = CallsScreen.outcomeText(entry)
    return entry.media.contains(.video) ? "\(outcome), \(L10n.string(.callLogVideo))" : outcome
  }
}

/// The calls with one contact: the call info screen's view model.
@MainActor
@Observable
public final class CallInfoViewModel: BaseViewModel {
  enum Confirmation {
    case deleteLog
    case block
  }

  /// Nil until the log is read.
  private(set) var entries: [CallLogEntry]?
  private(set) var conversation: Conversation?
  private(set) var confirmation: Confirmation?
  private(set) var availability = CallAvailability.notOffered
  private(set) var notice: String?
  let ipCall = CallIpPrompt()

  let conversationId: String
  private let calls: any CallsFacade
  private let getConversation: GetConversationByIdUseCase
  private let setBlocked: SetConversationBlockedUseCase

  init(
    conversationId: String, calls: any CallsFacade, getConversation: GetConversationByIdUseCase,
    setBlocked: SetConversationBlockedUseCase, globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.conversationId = conversationId
    self.calls = calls
    self.getConversation = getConversation
    self.setBlocked = setBlocked
    super.init(logCategory: .app, globalErrorHandler: globalErrorHandler)
  }

  var isBlocked: Bool { conversation?.blocked ?? false }

  /// A live direct chat, the only one that can be blocked or unblocked.
  var canBlock: Bool { conversation.map { $0.type == .direct && $0.status == .active } ?? false }

  var name: String {
    let name = conversation?.displayName ?? ""
    return name.isEmpty ? L10n.string(.chatUnknownUser) : name
  }

  func observeLog() async {
    for await next in calls.observeConversationLog(conversationID: conversationId) {
      entries = next
    }
  }

  func observeConversation() async {
    do {
      for try await next in getConversation(conversationId) { conversation = next }
    } catch {
      handleError(error, showGlobalBanner: false)
    }
  }

  func observeAvailability() async {
    for await next in calls.observeCallable(conversationID: conversationId) { availability = next }
  }

  func dismissNotice() { notice = nil }

  func askDeleteLog() { confirmation = .deleteLog }
  func dismissConfirmation() { confirmation = nil }

  /// Blocking asks first; unblocking applies at once, as in the chat.
  func toggleBlock() {
    if isBlocked { setBlockedState(false) } else { confirmation = .block }
  }

  func confirm() {
    guard let asked = confirmation else { return }
    confirmation = nil
    switch asked {
    case .deleteLog:
      launchWithErrorHandling { [calls, conversationId] in
        try await calls.deleteLog(conversationID: conversationId)
      }
    case .block:
      setBlockedState(true)
    }
  }

  func callBack(media: Set<CallMedia>) {
    launchWithErrorHandling { [self] in
      notice = await calls.place(
        conversationID: conversationId, media: media, ipCall: ipCall)
    }
  }

  func confirmIpCall() {
    launchWithErrorHandling { [self] in await ipCall.confirm(calls: calls) }
  }

  private func setBlockedState(_ blocked: Bool) {
    launchWithErrorHandling { [self] in
      let result = try await setBlocked(conversationId: conversationId, blocked: blocked)
      if case .error(let errorType) = result {
        log.warning("Failed to update block state: \(errorType)")
        showBanner(.actionFailed(messageKey: L10nKey.errorConversationUpdateFailed.rawValue))
      }
    }
  }
}

/// The calls with one contact, newest first under their days, over the contact's name and the
/// buttons to message or call back; its menu deletes the log, blocks and opens the chat.
struct CallInfoScreen: View {
  @Environment(\.nyxTheme) private var theme
  static let titleStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(24),
    letterSpacing: .ui(-1.2))
  static let actionSize: CGFloat = .ui(56)
  /// Material's `labelSmall`, which `Type.kt` does not override: the label under an action.
  static let labelSmall = NyxTextStyle(
    fontFamily: .systemDefault, fontWeight: .medium, fontSize: .ui(11), lineHeight: .ui(16),
    letterSpacing: .ui(0.5))
  static let dimmedAlpha: Float = 0.4

  @State private var viewModel: CallInfoViewModel
  @State private var showsMenu = false
  let onOpenChat: (String) -> Void
  let onBack: () -> Void

  init(
    viewModel: CallInfoViewModel, onOpenChat: @escaping (String) -> Void,
    onBack: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onOpenChat = onOpenChat
    self.onBack = onBack
  }

  var body: some View {
    ZStack {
      VStack(spacing: 0) {
        topBar
        ScrollView {
          VStack(spacing: 0) {
            header
            ForEach(CallInfoLog.days(viewModel.entries ?? [])) { day in
              section(day)
            }
          }
          .padding(.bottom, NyxDimensions.spacingLarge)
        }
      }
      .modalBlur(
        showsMenu || viewModel.confirmation != nil || viewModel.ipCall.pending != nil)
      overlays
    }
    .task { await viewModel.observeLog() }
    .task { await viewModel.observeConversation() }
    .task { await viewModel.observeAvailability() }
    .alert(
      viewModel.notice ?? "",
      isPresented: Binding(
        get: { viewModel.notice != nil }, set: { if !$0 { viewModel.dismissNotice() } })
    ) {}
    .onChange(of: viewModel.entries?.isEmpty == true, initial: true) { _, isEmpty in
      if isEmpty { onBack() }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.colors.background.color.ignoresSafeArea())
  }

  private var topBar: some View {
    HStack(spacing: NyxDimensions.spacingSmall) {
      NyxIconButton(action: onBack) {
        NyxIconView(
          icon: .chevronLeft, size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.settingsContentDescBack)
        )
        .foregroundStyle(theme.colors.content)
      }
      Text(L10n.string(.callInfoTitle))
        .nyxTextStyleInLineBox(Self.titleStyle)
        .foregroundStyle(theme.colors.content)
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: 0)
      NyxIconButton(action: { showsMenu = true }) {
        NyxIconView(
          icon: .dotsVertical, size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.chatMoreOptions)
        )
        .foregroundStyle(theme.colors.content)
      }
    }
    .padding(.horizontal, NyxDimensions.spacingSmall)
    .padding(.vertical, NyxDimensions.tabHeaderVerticalPaddingCompact)
    .frame(maxWidth: .infinity)
  }

  private var header: some View {
    let name = viewModel.name
    return VStack(spacing: NyxDimensions.spacingMedium) {
      AvatarImage(
        name: name, seed: viewModel.conversationId, picture: viewModel.conversation?.pictureRef,
        size: .ui(96),
        cornerRadius: .ui(32),
        contentDescription: nil)
      Text(name)
        .nyxTextStyle(NyxTypography.titleLarge)
        .foregroundStyle(theme.colors.content)
        .multilineTextAlignment(.center)
        .accessibilityAddTraits(.isHeader)
      HStack(spacing: NyxDimensions.spacingLarge) {
        action(.chatMenuActionChat, icon: .messageCircle) { onOpenChat(viewModel.conversationId) }
        action(.callVoiceCall, icon: .phone, dimmed: !viewModel.availability.buttonWorks) {
          viewModel.callBack(media: [.audio])
        }
        action(.callVideoCall, icon: .video, dimmed: !viewModel.availability.buttonWorks) {
          viewModel.callBack(media: [.audio, .video])
        }
      }
    }
    .padding(.horizontal, .ui(20))
    .padding(.vertical, NyxDimensions.spacingLarge)
    .frame(maxWidth: .infinity)
  }

  private func action(
    _ label: L10nKey, icon: NyxIcon, dimmed: Bool = false, perform: @escaping () -> Void
  ) -> some View {
    VStack(spacing: NyxDimensions.spacingSmall) {
      Button(action: perform) {
        NyxIconView(icon: icon, size: NyxDimensions.iconSizeMedium)
          .foregroundStyle(theme.colors.content)
          .frame(width: Self.actionSize, height: Self.actionSize)
          .background { Color.clear.glassFill(in: Circle()) }
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(L10n.string(label))
      Text(L10n.string(label))
        .nyxTextStyle(Self.labelSmall)
        .foregroundStyle(theme.colors.contentSecondary)
        .accessibilityHidden(true)
    }
    .opacity(dimmed ? Double(Self.dimmedAlpha) : 1)
  }

  private func section(_ day: CallInfoLog.Day) -> some View {
    VStack(spacing: 0) {
      Text(day.label)
        .nyxTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(theme.colors.contentSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, .ui(20))
        .padding(.top, NyxDimensions.spacingMedium)
        .padding(.bottom, NyxDimensions.spacingSmall)
        .accessibilityAddTraits(.isHeader)
      ForEach(day.entries) { row($0) }
    }
  }

  private func row(_ entry: CallLogEntry) -> some View {
    let time = ChatItemModel.timeText(Date(timeIntervalSince1970: Double(entry.createdAt) / 1_000))
    let duration = CallInfoLog.duration(entry)
    return HStack(spacing: .ui(12)) {
      NyxIconView(
        icon: NyxIcon.call(outcome: entry.outcome, direction: entry.direction),
        size: .ui(20)
      )
      .foregroundStyle(theme.colors.contentSecondary)
      VStack(alignment: .leading, spacing: .ui(2)) {
        Text(CallInfoLog.label(entry))
          .nyxTextStyle(CallsScreen.comingSoonSubtitleStyle)
          .foregroundStyle(theme.colors.content)
        if let duration {
          Text(duration)
            .nyxTextStyle(CallsScreen.detailStyle)
            .foregroundStyle(theme.colors.contentSecondary)
        }
      }
      Spacer(minLength: 0)
      Text(time)
        .nyxTextStyle(CallsScreen.detailStyle)
        .foregroundStyle(theme.colors.contentSecondary)
    }
    .padding(.horizontal, .ui(20))
    .padding(.vertical, .ui(10))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      [CallInfoLog.label(entry), time, duration].compactMap { $0 }.joined(separator: ", "))
  }

  private func closeMenu() { showsMenu = false }

  @ViewBuilder private var overlays: some View {
    if showsMenu {
      BottomSheetModal(title: "", onDismiss: closeMenu) {
        ChatMenuItem(label: L10n.string(.callInfoDeleteLog), icon: .trash) {
          showsMenu = false
          viewModel.askDeleteLog()
        }
        if viewModel.canBlock {
          ChatMenuItem(
            label: L10n.string(viewModel.isBlocked ? .chatMenuUnblock : .chatMenuBlock),
            icon: viewModel.isBlocked ? .userCheck : .userMinus
          ) {
            showsMenu = false
            viewModel.toggleBlock()
          }
        }
        ChatMenuItem(label: L10n.string(.chatMenuActionChat), icon: .messageCircle) {
          showsMenu = false
          onOpenChat(viewModel.conversationId)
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
        texts: texts(confirmation), onConfirm: viewModel.confirm,
        onDismiss: viewModel.dismissConfirmation)
    }
  }

  private func texts(_ confirmation: CallInfoViewModel.Confirmation) -> GroupConfirmationTexts {
    switch confirmation {
    case .deleteLog:
      GroupConfirmationTexts(
        title: L10n.string(.callInfoDeleteLogConfirmTitle),
        body: L10n.string(.callInfoDeleteLogConfirmBody),
        cancel: L10n.string(.buttonCancel), confirm: L10n.string(.chatMenuActionDelete))
    case .block:
      .blockContact(viewModel.name)
    }
  }
}
