import NyxDesignSystem
import NyxDomain
import Observation

/// What the archive shows.
public struct ArchivedChatsUiState: Sendable, Hashable {
  public var conversations: [Conversation]
  public var isLoading: Bool

  public init(conversations: [Conversation] = [], isLoading: Bool = true) {
    self.conversations = conversations
    self.isLoading = isLoading
  }
}

/// The one-shot instructions of the archive, which the screen hands to the composition root.
public enum ArchivedChatsEvent: Hashable, Sendable {
  case openChat(conversationId: String)
}

/// The archived direct chats and groups, or the archived whistles: the Chats tab's archive never
/// holds a whistle, and the Whistles tab's never holds a chat. The list follows the conversations
/// and offers the selection, which unarchives in place of archiving. The screen starts it as it
/// first appears (`onAppear()`).
@MainActor
@Observable
public final class ArchivedChatsViewModel: BaseViewModel {
  /// Which conversations an archive holds.
  public enum Listing: Sendable {
    case chats
    case whistles

    func holds(_ conversation: Conversation) -> Bool {
      switch self {
      case .chats: conversation.type == .direct || conversation.type == .group
      case .whistles: conversation.type == .whistle
      }
    }
  }

  public private(set) var state = ArchivedChatsUiState()

  private let listing: Listing
  private let getConversationsUseCase:
    any NoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>
  private let eventSource = ViewModelEvents<ArchivedChatsEvent>()

  /// The multi-select of the list.
  public let selection: ConversationSelection

  @ObservationIgnored private var hasAppeared = false

  public init(
    listing: Listing,
    getConversationsUseCase: any NoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>,
    selection: ConversationSelection,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.listing = listing
    self.getConversationsUseCase = getConversationsUseCase
    self.selection = selection
    super.init(logCategory: .chat, globalErrorHandler: globalErrorHandler)
  }

  /// The screen's one-shot instructions. Each read subscribes anew; an event sent with no
  /// subscriber is dropped.
  public var events: AsyncStream<ArchivedChatsEvent> { eventSource.stream }

  /// The screen has appeared: follows the conversations, the first time.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    launchWithErrorHandling { [self] in
      do {
        for try await conversations in try await getConversationsUseCase() {
          try Task.checkCancellation()
          let archived = conversations.filter { listing.holds($0) && $0.isArchived }.byActivity()
          selection.onRowsChanged(archived)
          state.conversations = archived
          state.isLoading = false
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("The archive failed to load: \(errorTypeName(error))")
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
}
