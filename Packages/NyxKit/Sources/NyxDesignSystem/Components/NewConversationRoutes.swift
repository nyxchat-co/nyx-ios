import NyxDomain

/// Where a choice of the new-conversation sheet leads, for the composition root to carry out.
public enum NewConversationRoute: Hashable, Sendable {
  /// `Destinations.NEW_CONTACT`, single-top.
  case newContact
  /// The app-wide create-group modal, which opens the member picker once the group exists.
  case newGroup
  /// The organisation directory, where a whistle starts: `Destinations.ORG_DIRECTORY`, single-top.
  case newWhistle
  /// The note to self's chat.
  case noteToSelf(conversationId: String)

  /// Carries the route out with the closures of the screen that holds the sheet.
  public func open(
    onNewContact: () -> Void, onCreateGroup: () -> Void, onOpenDirectory: () -> Void,
    onOpenChat: (String) -> Void
  ) {
    switch self {
    case .newContact: onNewContact()
    case .newGroup: onCreateGroup()
    case .newWhistle: onOpenDirectory()
    case .noteToSelf(let conversationId): onOpenChat(conversationId)
    }
  }
}

/// Where the four choices of the new-conversation sheet lead. The
/// Chats tab and the Whistles tab open the same sheet, so both view models hand its choices to one
/// of these instead of each keeping a copy.
///
/// Not shared between the two: the guard of `openNoteToSelf` belongs to the view model that holds
/// the instance.
@MainActor
public final class NewConversationRoutes {
  private let openNoteToSelfUseCase: OpenNoteToSelfUseCase
  private let send: (NewConversationRoute) -> Void

  /// Whether a call of `openNoteToSelf` is still creating or finding the conversation.
  private var isOpeningNote = false

  public init(
    openNoteToSelfUseCase: OpenNoteToSelfUseCase, send: @escaping (NewConversationRoute) -> Void
  ) {
    self.openNoteToSelfUseCase = openNoteToSelfUseCase
    self.send = send
  }

  public func newContact() {
    send(.newContact)
  }

  public func newGroup() {
    send(.newGroup)
  }

  public func newWhistle() {
    send(.newWhistle)
  }

  /// Opens the note to self, creating its conversation the first time. A call while the first one
  /// is still being answered is ignored. A failure to create it opens nothing and is thrown to the
  /// caller.
  ///
  /// A hidden note opens only once `askCode` runs the action it is given, which it does for the
  /// right secret code and never otherwise. The chat stays hidden from the lists.
  public func openNoteToSelf(askCode: (_ onRight: @escaping () -> Void) -> Void) async throws {
    guard !isOpeningNote else { return }
    isOpeningNote = true
    defer { isOpeningNote = false }
    let note = try await openNoteToSelfUseCase()
    let open = { [send] in send(.noteToSelf(conversationId: note.id)) }
    if note.isHidden { askCode(open) } else { open() }
  }
}
