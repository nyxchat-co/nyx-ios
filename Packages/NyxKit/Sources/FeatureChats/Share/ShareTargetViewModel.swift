import NyxDesignSystem
import NyxDomain
import Observation

/// What "Share to" shows.
public struct ShareTargetUiState: Sendable, Equatable {
  public var isLoading = true
  public var query = ""
  public var targets = ShareTargets(chats: [], whistles: [])

  public init(
    isLoading: Bool = true, query: String = "",
    targets: ShareTargets = ShareTargets(chats: [], whistles: [])
  ) {
    self.isLoading = isLoading
    self.query = query
    self.targets = targets
  }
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

/// The "Share to" screen: the conversations that can take the share, and the pick that hands the
/// share to one of them: nyx-android's `ui/share/ShareTargetViewModel.kt`. Nothing is sent from
/// here; the chat opens with the items in its composer.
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
  private let pendingShare: PendingShareStore
  private let eventSource = ViewModelEvents<ShareTargetEvent>()
  /// Asks the secret code when the note to self is hidden; its dialogs are drawn by the screen.
  public let selection: ConversationSelection
  @ObservationIgnored private var newConversationRoutes: NewConversationRoutes?

  @ObservationIgnored private var conversations: [Conversation] = []
  @ObservationIgnored private var noteTitle = ""
  @ObservationIgnored private var hasAppeared = false
  /// A row was tapped, or the user backed out: the share is no longer this screen's to drop.
  @ObservationIgnored private var hasChosen = false

  public init(
    getConversationsUseCase: any NoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>,
    filterShareTargetsUseCase: FilterShareTargetsUseCase,
    openNoteToSelfUseCase: OpenNoteToSelfUseCase,
    selection: ConversationSelection,
    pendingShare: PendingShareStore,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.getConversationsUseCase = getConversationsUseCase
    self.filterShareTargetsUseCase = filterShareTargetsUseCase
    self.selection = selection
    self.pendingShare = pendingShare
    super.init(logCategory: .chat, globalErrorHandler: globalErrorHandler)
    newConversationRoutes = NewConversationRoutes(openNoteToSelfUseCase: openNoteToSelfUseCase) {
      [weak self] route in
      if case .noteToSelf(let conversationId) = route { self?.onTargetClicked(conversationId) }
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
      do {
        for try await conversations in try await getConversationsUseCase() {
          try Task.checkCancellation()
          self.conversations = conversations
          state.isLoading = false
          refilter()
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Failed to load share targets: \(errorTypeName(error))")
        conversations = []
        state.isLoading = false
        state.targets = ShareTargets(chats: [], whistles: [])
      }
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

  /// The user picked the note to self: its conversation is created if this is the first time, and a
  /// hidden one opens only once the secret code was right, as from the chat list.
  private func onNoteClicked() {
    launchWithErrorHandling { [self] in
      try await newConversationRoutes?.openNoteToSelf(askCode: selection.askCode)
    }
  }

  /// The user picked `conversationId`: the chat opens in place of this screen, so Back from the
  /// chat leaves for the list, and claims the share for its composer.
  public func onTargetClicked(_ conversationId: String) {
    if conversationId == Conversation.noteToSelfStandInId { return onNoteClicked() }
    // A second tap, on another row say, would pop the chat the first one just opened
    if hasChosen { return }
    hasChosen = true
    if !pendingShare.chooseTarget(conversationId) {
      // Nothing waits (a second tap, a share that was replaced): leave
      eventSource.send(.navigateBack)
      return
    }
    eventSource.send(.openChat(conversationId: conversationId))
  }

  /// Back: the share is dropped and nothing is sent.
  public func onCancel() {
    hasChosen = true
    pendingShare.cancel()
    eventSource.send(.navigateBack)
  }

  /// The screen left without a pick, by the system's back gesture: the share is dropped.
  public override func onCleared() {
    if !hasChosen { pendingShare.cancel() }
  }

  private func refilter() {
    state.targets = filterShareTargetsUseCase(
      conversations: conversations, query: state.query, noteTitle: noteTitle)
  }
}
