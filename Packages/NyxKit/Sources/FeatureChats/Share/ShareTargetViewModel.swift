import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// What "Share to" shows.
///
/// Its description leaves out the text, the query and the chats: the user's own.
public struct ShareTargetUiState: Sendable, Equatable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var isLoading = true
  public var query = ""
  public var targets = ShareTargets(chats: [], whistles: [])
  /// The chats picked to send to, in the order picked, the note to self under
  /// `Conversation.noteToSelfStandInId`; empty while a tap opens a chat.
  public var selectedIds: [String] = []
  /// The text that goes with the share: the shared one until the user edits it.
  public var text = ""
  /// A send to several chats is being set going.
  public var isSending = false
  /// Why it was refused, or nil.
  public var error: L10nKey?

  public init(
    isLoading: Bool = true, query: String = "",
    targets: ShareTargets = ShareTargets(chats: [], whistles: []), selectedIds: [String] = [],
    text: String = "", isSending: Bool = false, error: L10nKey? = nil
  ) {
    self.isLoading = isLoading
    self.query = query
    self.targets = targets
    self.selectedIds = selectedIds
    self.text = text
    self.isSending = isSending
    self.error = error
  }

  public var isSelecting: Bool { !selectedIds.isEmpty }

  public func isSelected(_ conversation: Conversation) -> Bool {
    selectedIds.contains(
      conversation.isNoteToSelf ? Conversation.noteToSelfStandInId : conversation.id)
  }

  public var description: String {
    "ShareTargetUiState(selected=\(selectedIds.count), isSending=\(isSending), "
      + "hasError=\(error != nil))"
  }

  public var debugDescription: String { description }
}

/// The one-shot instructions of "Share to", which the screen hands to the composition root: where
/// Android's view model calls its `NavigationHandler`.
public enum ShareTargetEvent: Hashable, Sendable {
  /// The share was handed to the conversation: open its chat in place of the picker,
  /// `navigate(chatRoute(id)) { popUpTo(SHARE_TARGET) { inclusive = true } }`.
  case openChat(conversationId: String)
  /// Leave the picker: `navigateUp()`.
  case navigateBack
}

/// The "Share to" screen: the conversations that can take the share (`docs/protocols/attachments.md`,
/// "On the device"): nyx-android's `ui/share/ShareTargetViewModel.kt`. A tap hands the share to one
/// chat, which opens with the items in its composer; nothing is sent. A long press starts a
/// selection instead, and its button sends to all the chats picked without opening one, or opens
/// the chat when only one is picked. A send says that it started, and one that went nowhere says
/// so.
///
/// Android loads in the view model's `init`. Here it loads when the screen first appears
/// (`onAppear()`) and building the view model does nothing: SwiftUI runs a screen's initializer on
/// every evaluation of its parent and keeps only the first `@State` value.
///
/// A share waits in `pendingShare` until a conversation is picked. Android's Back drops it through
/// `onCancel()`; iOS also pops the screen with the system's back gesture, which clears the view
/// model without calling `onCancel()`, so `onCleared()` drops the share when nothing was chosen:
/// without it the shell would open the picker again for the same share.
@MainActor
@Observable
public final class ShareTargetViewModel: BaseViewModel {
  public private(set) var state = ShareTargetUiState()

  private let getConversationsUseCase:
    any NoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>
  private let filterShareTargetsUseCase: FilterShareTargetsUseCase
  private let openNoteToSelfUseCase: OpenNoteToSelfUseCase
  private let shareToChatsUseCase: ShareToChatsUseCase
  private let pendingShare: PendingShareStore
  private let notifier: InAppNotifier
  private let eventSource = ViewModelEvents<ShareTargetEvent>()
  /// Asks the secret code when the note to self is hidden; its dialogs are drawn by the screen.
  public let selection: ConversationSelection
  @ObservationIgnored private var openingRoutes: NewConversationRoutes?
  @ObservationIgnored private var pickingRoutes: NewConversationRoutes?

  @ObservationIgnored private var conversations: [Conversation] = []
  @ObservationIgnored private var notReady: Set<String> = []
  /// The conversations were read: a list that failed to load stays empty.
  @ObservationIgnored private var hasConversations = false
  private let observeChatSetup: ObserveChatSetupUseCase
  @ObservationIgnored private var noteTitle = ""
  @ObservationIgnored private var hasAppeared = false
  /// The share was handed on or dropped, and the picker is leaving.
  @ObservationIgnored private var hasChosen = false
  /// The share the picker is for.
  @ObservationIgnored private var share: SharedContent?

  public init(
    getConversationsUseCase: any NoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>,
    filterShareTargetsUseCase: FilterShareTargetsUseCase,
    openNoteToSelfUseCase: OpenNoteToSelfUseCase,
    shareToChatsUseCase: ShareToChatsUseCase,
    selection: ConversationSelection,
    pendingShare: PendingShareStore,
    notifier: InAppNotifier,
    observeChatSetup: ObserveChatSetupUseCase,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.observeChatSetup = observeChatSetup
    self.getConversationsUseCase = getConversationsUseCase
    self.filterShareTargetsUseCase = filterShareTargetsUseCase
    self.openNoteToSelfUseCase = openNoteToSelfUseCase
    self.shareToChatsUseCase = shareToChatsUseCase
    self.selection = selection
    self.pendingShare = pendingShare
    self.notifier = notifier
    super.init(logCategory: .chat, globalErrorHandler: globalErrorHandler)
    openingRoutes = NewConversationRoutes(openNoteToSelfUseCase: openNoteToSelfUseCase) {
      [weak self] route in
      if case .noteToSelf(let conversationId) = route { self?.open(conversationId) }
    }
    pickingRoutes = NewConversationRoutes(openNoteToSelfUseCase: openNoteToSelfUseCase) {
      [weak self] _ in self?.add(Conversation.noteToSelfStandInId)
    }
  }

  /// The screen's one-shot instructions. Each read subscribes anew; an event sent with no
  /// subscriber is dropped.
  public var events: AsyncStream<ShareTargetEvent> { eventSource.stream }

  /// The screen has appeared: starts following the conversations the first time, as Android's
  /// `init` does, and does nothing on later calls.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    launchWithErrorHandling { [self] in
      for await next in observeChatSetup.notReady() {
        try Task.checkCancellation()
        notReady = next
        if hasConversations { refilter() }
      }
    }
    launchWithErrorHandling { [self] in
      do {
        for try await conversations in try await getConversationsUseCase() {
          try Task.checkCancellation()
          self.conversations = conversations
          hasConversations = true
          state.isLoading = false
          refilter()
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Failed to load share targets: \(errorTypeName(error))")
        conversations = []
        hasConversations = false
        state.isLoading = false
        state.targets = ShareTargets(chats: [], whistles: [])
      }
    }
  }

  /// A share that takes this one's place starts over, for as long as the screen shows: chats picked
  /// for one thing never get another. The screen runs it as its task.
  public func followShare() async {
    for await content in pendingShare.awaitingTarget {
      if let content { adopt(content) }
    }
  }

  public func onQueryChanged(_ text: String) {
    state.query = text
    refilter()
  }

  /// The localized "Note to self" the search matches the note row by; the screen owns the
  /// resources.
  public func onNoteTitleChanged(_ title: String) {
    guard title != noteTitle else { return }
    noteTitle = title
    refilter()
  }

  public func onTextChanged(_ text: String) {
    state.text = text
    state.error = nil
  }

  /// A short tap: while chats are picked it picks or lets go; otherwise the chat opens in place of
  /// this screen, so Back from the chat leaves for the list, and claims the share for its composer.
  public func onTargetClicked(_ conversationId: String) {
    if state.isSelecting { return onTargetSelected(conversationId) }
    if conversationId == Conversation.noteToSelfStandInId { return onNoteClicked() }
    open(conversationId)
  }

  /// A long press or VoiceOver's "Select": picks the chat, or lets it go, and sends nothing. A
  /// whistle thread is not picked, nor a chat past `ForwardRules.maxTargets`, and a hidden note to
  /// self only once the secret code was right.
  public func onTargetSelected(_ conversationId: String) {
    if hasChosen || state.isSending { return }
    _ = currentShare()
    let isNote = state.targets.note?.id == conversationId
    let key = isNote ? Conversation.noteToSelfStandInId : conversationId
    if state.selectedIds.contains(key) { return remove(key) }
    if !isNote && !state.targets.chats.contains(where: { $0.id == conversationId }) { return }
    // A note that is not listed is new or hidden: a hidden one asks its code first
    guard conversationId == Conversation.noteToSelfStandInId else { return add(key) }
    launchWithErrorHandling { [self] in
      try await pickingRoutes?.openNoteToSelf(askCode: selection.askCode)
    }
  }

  /// The button under a selection: one chat opens, as by a tap; several are sent the share, and
  /// none opens.
  public func onSend() {
    if hasChosen || state.isSending || !state.isSelecting { return }
    // Nothing to send: the share is gone
    guard let content = currentShare() else { return leaveWithNothingSent() }
    // A newer share just took the old one's place, and its selection is empty
    if !state.isSelecting { return }
    let keys = state.selectedIds
    let text = state.text
    if keys.count == 1 {
      // The code of a hidden note was asked when it was picked
      launchWithErrorHandling { [self] in open(try await conversationId(of: keys[0]), text: text) }
      return
    }
    state.isSending = true
    state.error = nil
    launchWithErrorHandling { [self] in
      do {
        var ids: [String] = []
        for key in keys { ids.append(try await conversationId(of: key)) }
        let sent = try await shareToChatsUseCase(
          ShareToChatsParams(content: content, text: text, targetConversationIds: ids))
        if sent != nil { notifier.show(.forwardStarted) }
        // Back during the send has left the picker already
        if hasChosen { return }
        if sent != nil { leave() } else { leaveWithNothingSent() }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Share not sent: \(errorTypeName(error))")
        if hasChosen { return }
        state.isSending = false
        state.error = Self.refusal(error)
      }
    }
  }

  /// Back: leaves the selection first; with none, the share is dropped and nothing is sent.
  public func onCancel() {
    // Leaving already: a second Back, or one while a chat or the list takes over
    if hasChosen { return }
    if state.isSelecting && !state.isSending {
      state.selectedIds = []
      state.text = share?.text ?? ""
      state.error = nil
      return
    }
    pendingShare.cancel()
    leave()
  }

  /// The screen left without a pick, by the system's back gesture: the share is dropped.
  public override func onCleared() {
    if !hasChosen { pendingShare.cancel() }
  }

  /// The share the picker is for: the one that waits, or the one taken to be sent.
  private func currentShare() -> SharedContent? {
    if let waiting = pendingShare.awaitingContent { adopt(waiting) }
    return share
  }

  private func adopt(_ content: SharedContent) {
    // The same one again, after a send that stored nothing: the chats picked for it stay
    if content == share { return }
    share = content
    state.selectedIds = []
    state.text = content.text ?? ""
    state.error = nil
  }

  private func add(_ key: String) {
    if state.selectedIds.count >= ForwardRules.maxTargets || state.selectedIds.contains(key) {
      return
    }
    state.selectedIds.append(key)
    state.error = nil
  }

  private func remove(_ key: String) {
    state.selectedIds.removeAll { $0 == key }
    if state.selectedIds.isEmpty { state.text = share?.text ?? "" }
    state.error = nil
  }

  /// The user picked the note to self: its conversation is created if this is the first time, and a
  /// hidden one opens only once the secret code was right, as from the chat list.
  private func onNoteClicked() {
    launchWithErrorHandling { [self] in
      try await openingRoutes?.openNoteToSelf(askCode: selection.askCode)
    }
  }

  /// The conversation a picked key stands for: the note to self is created if this is the first
  /// time.
  private func conversationId(of key: String) async throws -> String {
    guard key == Conversation.noteToSelfStandInId else { return key }
    return try await openNoteToSelfUseCase().id
  }

  /// Hands the share to `conversationId`, with `text` in place of the shared one when given, and
  /// opens that chat.
  private func open(_ conversationId: String, text: String? = nil) {
    // A second tap, on another row say, would pop the chat the first one just opened
    if hasChosen { return }
    guard let content = currentShare(),
      pendingShare.chooseTarget(content, conversationId, text: text)
    else { return leaveWithNothingSent() }
    hasChosen = true
    eventSource.send(.openChat(conversationId: conversationId))
  }

  private func leave() {
    hasChosen = true
    eventSource.send(.navigateBack)
  }

  /// The share did not go: one that took its place keeps the picker; one that is gone is said, and
  /// left.
  private func leaveWithNothingSent() {
    if pendingShare.isAwaitingTarget {
      state.isSending = false
      return
    }
    notifier.show(.error, .shareErrorCannotShare)
    leave()
  }

  private static func refusal(_ error: any Error) -> L10nKey {
    guard case AppError.validationError(_, _, let field, _) = error else {
      return .shareErrorCannotShare
    }
    return switch field {
    case ShareToChatsUseCase.fieldText: .errorMessageTooLong
    case ShareToChatsUseCase.fieldTooLarge: .attachmentErrorTooLarge
    case ShareToChatsUseCase.fieldTooLong: .attachmentErrorTooLong
    default: .shareErrorCannotShare
    }
  }

  private func refilter() {
    state.targets = filterShareTargetsUseCase(
      conversations: conversations, query: state.query, noteTitle: noteTitle, notReady: notReady)
    // What can still be picked, whatever the search hides
    let open = Set(
      filterShareTargetsUseCase(
        conversations: conversations, noteTitle: noteTitle, notReady: notReady
      ).chats.map(\.id))
    state.selectedIds.removeAll {
      $0 != Conversation.noteToSelfStandInId && !open.contains($0)
    }
  }
}
