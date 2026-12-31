/// The conversations "Share to" offers, split the way the app keeps them apart: nyx-android's
/// `ShareTargets`.
public struct ShareTargets: Sendable, Hashable {
  /// Direct chats and groups.
  public var chats: [Conversation]
  /// Whistle threads, listed under a heading of their own: the Chats tab never mixes them in, and
  /// a source who shares into one gets the whistle warnings in the chat.
  public var whistles: [Conversation]
  /// The note to self, listed first: the stored conversation, or the stand-in
  /// (`Conversation.noteToSelf()`) while it does not exist yet; nil when the search does not match
  /// it.
  public var note: Conversation?

  public init(chats: [Conversation], whistles: [Conversation], note: Conversation? = nil) {
    self.chats = chats
    self.whistles = whistles
    self.note = note
  }

  public var isEmpty: Bool { note == nil && chats.isEmpty && whistles.isEmpty }
}

/// Keeps the conversations that can take a share right now: nyx-android's
/// `FilterShareTargetsUseCase`.
///
/// ACTIVE ones only: a pending invitation, a closed whistle and a group we left take nothing new,
/// nor does a chat a linked device cannot write in yet (`notReady`).
/// The note to self is always offered, first, as the chat list pins it: the stored row, or the
/// stand-in before the first open creates it. Its row has no name of its own, so a search matches
/// it by the localized title the caller passes as `noteTitle`.
/// What a particular peer receives (its `features`, a whistle's record) is checked by the chat
/// when the items enter its composer, as for any pick.
public struct FilterShareTargetsUseCase: Sendable {
  /// The longest query used, in UTF-16 code units.
  static let maxQueryLength = 100

  public init() {}

  /// The active, unarchived conversations whose display name contains `query`, trimmed and cut at
  /// `maxQueryLength`, ignoring case, pinned ones first and then the most recently updated.
  public func callAsFunction(
    conversations: [Conversation], query: String = "", noteTitle: String = "",
    notReady: Set<String> = []
  ) -> ShareTargets {
    // Kotlin's `trim().take(100)`: the first 100 code units of the trimmed query
    let needle = String(
      decoding: Array(query.kotlinTrimmed.utf16.prefix(Self.maxQueryLength)), as: UTF16.self)
    let matches = SearchText.matcher(for: needle)
    let note =
      needle.isEmpty || matches(noteTitle)
      ? conversations.first { $0.isNoteToSelf } ?? .noteToSelf() : nil
    let offered =
      conversations
      .filter { $0.status == .active && !$0.blocked && !$0.isNoteToSelf && !$0.isArchived }
      .filter { !notReady.contains($0.id) }
      .filter { needle.isEmpty || matches($0.displayName) }
      .stableSorted { lhs, rhs in
        if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
        return lhs.updatedAt > rhs.updatedAt
      }
    return ShareTargets(
      chats: offered.filter { $0.type != .whistle },
      whistles: offered.filter { $0.type == .whistle }, note: note)
  }
}
