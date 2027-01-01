import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// What the forward picker shows. The ids, the query and the comment stay out of
/// `description`: they are the user's own chats and words.
struct ForwardPickerState: Equatable, CustomStringConvertible {
  /// How many chats the "Recent" section lists.
  static let recentCount = 4

  /// The chats a forward can go to, most recently active first.
  var candidates: [Conversation] = []
  /// The note to self, listed above them: the stored row, or the stand-in
  /// (`Conversation.noteToSelf()`) until its first open creates it.
  var note = Conversation.noteToSelf()
  /// The localized "Note to self", which a search matches the note by.
  var noteTitle = ""
  /// What the user is searching the chats for.
  var query = ""
  /// The chats picked, in the order they were picked.
  var selectedIds: [String] = []
  /// The text that follows the forwarded messages in each chat.
  var comment = ""
  /// A forward is being set going.
  var sending = false
  /// Why the forward was refused, or nil.
  var error: L10nKey?

  /// The chats to list: those whose name holds the query, or, with no query, the recent ones first
  /// and then all of them by name.
  var sections: ForwardSections {
    let needle = KotlinText.trim(query)
    if needle.isEmpty {
      let others = candidates.dropFirst(Self.recentCount).sorted {
        $0.displayName.lowercased() < $1.displayName.lowercased()
      }
      return ForwardSections(
        recent: Array(candidates.prefix(Self.recentCount)), others: others, searching: false,
        note: note)
    }
    let matches = SearchText.matcher(for: needle)
    let found = candidates.filter { matches($0.displayName) }
    return ForwardSections(
      recent: [], others: found, searching: true, note: matches(noteTitle) ? note : nil)
  }

  var canSend: Bool { !selectedIds.isEmpty && !sending }

  var atLimit: Bool { selectedIds.count >= ForwardRules.maxTargets }

  var description: String {
    "ForwardPickerState(candidates=\(candidates.count), selected=\(selectedIds.count), sending=\(sending), hasError=\(error != nil))"
  }
}

/// The chats of the picker as it lists them, `note` first. `recent` is empty while `searching`;
/// `note` is nil when the search does not match it.
struct ForwardSections: Equatable {
  var recent: [Conversation]
  var others: [Conversation]
  var searching: Bool
  var note: Conversation?
}

/// The forward picker: the chats a forward can go to, a search over them, the chats picked
/// and the optional comment. Sending hands the forward to `ForwardMessagesUseCase`, which does it
/// on tasks of its own, so the picker closes at once and leaving the screen does not stop it.
///
/// One instance serves the chat screen for as long as it is open, so `reset()` starts every
/// opening from nothing picked. It follows the chats from the first `start()`.
@MainActor
@Observable
final class ForwardPickerViewModel {
  private(set) var state = ForwardPickerState()

  @ObservationIgnored private let getConversations: GetConversationsUseCase
  @ObservationIgnored private let forward: ForwardMessagesUseCase
  @ObservationIgnored private let openNoteToSelf: OpenNoteToSelfUseCase
  @ObservationIgnored private let observeChatSetup: ObserveChatSetupUseCase
  /// The chats as last read, and those of them that take nothing on this device yet.
  @ObservationIgnored private var conversations: [Conversation]?
  @ObservationIgnored private var notReady: Set<String>?
  /// Asks the secret code when the note to self is hidden; the sheet draws its dialogs.
  let selection: ConversationSelection
  @ObservationIgnored private let log = NyxLog(.chat)

  init(
    getConversations: GetConversationsUseCase, openNoteToSelf: OpenNoteToSelfUseCase,
    forward: ForwardMessagesUseCase, selection: ConversationSelection,
    observeChatSetup: ObserveChatSetupUseCase
  ) {
    self.observeChatSetup = observeChatSetup
    self.selection = selection
    self.getConversations = getConversations
    self.forward = forward
    self.openNoteToSelf = openNoteToSelf
  }

  /// Follows the chats while the picker is on screen; the screen runs it as a task of the sheet.
  func follow() async {
    await withTaskGroup(of: Void.self) { group in
      group.addTask { await self.followNotReady() }
      group.addTask { await self.followChats() }
    }
  }

  private func followChats() async {
    do {
      for try await next in getConversations() {
        conversations = next
        refilter()
      }
    } catch is CancellationError {
      return
    } catch {
      log.error("Chats not loaded for the picker: \(errorTypeName(error))")
    }
  }

  private func followNotReady() async {
    for await next in observeChatSetup.notReady() {
      notReady = next
      refilter()
    }
    // A directory with no answer leaves every chat as any other
    if notReady == nil, !Task.isCancelled {
      notReady = []
      refilter()
    }
  }

  /// Nothing is offered before both are known, so no chat shows that is then taken away.
  private func refilter() {
    guard let conversations, let notReady else { return }
    let note = conversations.first { $0.isNoteToSelf } ?? .noteToSelf()
    let candidates = conversations.filter {
      ForwardRules.acceptsForward($0) && !$0.isNoteToSelf && !notReady.contains($0.id)
    }
    .byActivity()
    state.candidates = candidates
    state.note = note
    // A chat that stopped taking forwards while it was picked is no longer picked
    state.selectedIds = state.selectedIds.filter { id in
      KotlinText.equals(note.id, id) || candidates.contains { KotlinText.equals($0.id, id) }
    }
  }

  /// Starts a new opening of the picker: nothing picked, no query, no comment.
  func reset() {
    state.query = ""
    state.selectedIds = []
    state.comment = ""
    state.sending = false
    state.error = nil
  }

  /// The localized "Note to self" a search matches the note by; the sheet owns the resources.
  func onNoteTitleChange(_ title: String) {
    state.noteTitle = title
  }

  func onQueryChange(_ query: String) {
    state.query = query
  }

  func onCommentChange(_ comment: String) {
    state.comment = comment
    state.error = nil
  }

  /// A tap on a chat: picks it, or lets it go; a chat past `ForwardRules.maxTargets` is not picked.
  func toggle(_ conversationId: String) {
    if let index = state.selectedIds.firstIndex(where: { KotlinText.equals($0, conversationId) }) {
      state.selectedIds.remove(at: index)
    } else if !state.atLimit {
      state.selectedIds.append(conversationId)
    } else {
      return
    }
    state.error = nil
  }

  /// Forwards `messageIds` of `sourceConversationId` to the chats picked. A refusal keeps the
  /// picker open and says why; otherwise `onSent` is called, once, with the number of chats it is
  /// going to.
  func send(
    from sourceConversationId: String, messageIds: [String],
    onSent: @escaping @MainActor (Int) -> Void
  ) {
    send(from: sourceConversationId, messageIds: messageIds, onSent: onSent, codeGiven: false)
  }

  private func send(
    from sourceConversationId: String, messageIds: [String],
    onSent: @escaping @MainActor (Int) -> Void, codeGiven: Bool
  ) {
    let picked = state
    if !picked.canSend { return }
    state.sending = true
    state.error = nil
    Task {
      do {
        let result = try await forward(
          ForwardParams(
            sourceConversationId: sourceConversationId, messageIds: messageIds,
            targetConversationIds: try await resolveTargets(
              picked.selectedIds, codeGiven: codeGiven),
            comment: picked.comment))
        state.sending = false
        onSent(result.targets)
      } catch is HiddenNote {
        // Nothing is sent until the right code opens the note, as when it is opened from the list
        state.sending = false
        selection.askCode { [self] in
          send(
            from: sourceConversationId, messageIds: messageIds, onSent: onSent, codeGiven: true)
        }
      } catch let error as AppError {
        state.sending = false
        state.error = Self.refusal(error)
      } catch is CancellationError {
        state.sending = false
      } catch {
        log.error("Forward failed: \(errorTypeName(error))")
        state.sending = false
        state.error = .forwardRefused
      }
    }
  }

  /// The picked ids with the stand-in of the note replaced by the real note, which this creates the
  /// first time. A hidden note takes nothing until the secret code was right (`codeGiven`).
  private func resolveTargets(_ picked: [String], codeGiven: Bool) async throws -> [String] {
    guard picked.contains(Conversation.noteToSelfStandInId) else { return picked }
    let note = try await openNoteToSelf()
    if note.isHidden && !codeGiven { throw HiddenNote() }
    return picked.map { $0 == Conversation.noteToSelfStandInId ? note.id : $0 }
  }

  /// The note to self is hidden, and the secret code has not been asked yet.
  private struct HiddenNote: Error {}

  private static func refusal(_ error: AppError) -> L10nKey {
    guard case .validationError(_, _, let field, _) = error else { return .forwardRefused }
    return switch field {
    case ForwardMessagesUseCase.fieldTargets: .forwardRefusedTargets
    case ForwardMessagesUseCase.fieldItems: .forwardRefusedNotHere
    default: .forwardRefused
    }
  }
}
