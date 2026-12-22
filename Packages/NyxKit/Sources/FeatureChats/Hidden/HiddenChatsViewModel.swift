import NyxDesignSystem
import NyxDomain
import Observation

/// What the hidden list shows.
public struct HiddenChatsUiState: Sendable, Hashable {
  public var conversations: [Conversation]
  public var isLoading: Bool

  public init(conversations: [Conversation] = [], isLoading: Bool = true) {
    self.conversations = conversations
    self.isLoading = isLoading
  }
}

/// The one-shot instructions of the hidden list, which the screen hands to the composition root.
public enum HiddenChatsEvent: Hashable, Sendable {
  /// Open the conversation: `navigate(Destinations.chatRoute(conversationId))`.
  case openChat(conversationId: String)
  /// Close the list: `popUpTo(Destinations.HIDDEN_CHATS) { inclusive = true }`.
  case close
}

/// The hidden chats: nyx-android's `ui/hidden/HiddenChatsViewModel.kt`. Open only while
/// `HiddenReveal` says the secret code revealed them. The list reads the hidden conversations only
/// while revealed; the moment the reveal ends (the chat list is shown again, the app locks) the
/// screen closes itself back to the chat list.
///
/// It offers the selection with reveal ("Unhide") in place of hide. The screen starts it as it
/// first appears (`onAppear()`, Android's `init`).
@MainActor
@Observable
public final class HiddenChatsViewModel: BaseViewModel {
  public private(set) var state = HiddenChatsUiState()

  private let getHiddenConversations:
    any NoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>
  private let hiddenReveal: HiddenReveal
  private let eventSource = ViewModelEvents<HiddenChatsEvent>()

  /// The multi-select of the list, with Unhide in place of Hide.
  public let selection: ConversationSelection

  @ObservationIgnored private var hasAppeared = false
  @ObservationIgnored private var listJob: Task<Void, Never>?

  public init(
    getHiddenConversations: any NoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>,
    hiddenReveal: HiddenReveal,
    selection: ConversationSelection,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.getHiddenConversations = getHiddenConversations
    self.hiddenReveal = hiddenReveal
    self.selection = selection
    super.init(logCategory: .chat, globalErrorHandler: globalErrorHandler)
  }

  /// The screen's one-shot instructions. Each read subscribes anew; an event sent with no
  /// subscriber is dropped.
  public var events: AsyncStream<HiddenChatsEvent> { eventSource.stream }

  /// The screen has appeared: follows the reveal, the first time. Revealed, the list follows the
  /// hidden conversations; not revealed (any more), nothing of this screen stays.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    launchWithErrorHandling { [self] in
      for await revealed in hiddenReveal.revealed {
        try Task.checkCancellation()
        listJob?.cancel()
        listJob = nil
        if revealed {
          followHidden()
        } else {
          selection.exit()
          state.conversations = []
          state.isLoading = false
          eventSource.send(.close)
        }
      }
    }
  }

  private func followHidden() {
    listJob = launchWithErrorHandling { [self] in
      do {
        for try await rows in try await getHiddenConversations() {
          try Task.checkCancellation()
          selection.onRowsChanged(rows)
          state.conversations = rows
          state.isLoading = false
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("The hidden list failed to load: \(errorTypeName(error))")
        state.conversations = []
        state.isLoading = false
      }
    }
  }

  /// A tap opens the chat, or toggles the row while the list is selecting.
  public func onConversationClicked(_ conversationId: String) {
    if let conversation = state.conversations.first(where: { $0.id == conversationId }),
      selection.onRowTap(conversation)
    {
      return
    }
    eventSource.send(.openChat(conversationId: conversationId))
  }

  public func onConversationLongPressed(_ conversation: Conversation) {
    selection.onLongPress(conversation)
  }

  public func onSelectAllClicked() {
    selection.selectAll(state.conversations)
  }

  /// Leaving closes the list for good: the next time it is the code again.
  public func onBackClicked() {
    hiddenReveal.conceal()
  }
}
