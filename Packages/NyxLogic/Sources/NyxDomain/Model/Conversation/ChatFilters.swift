/// The conversation filters of the chats screen. The raw value is the Kotlin name.
public enum ChatFilter: String, Sendable, Hashable, CaseIterable {
  case all = "ALL"
  case messages = "MESSAGES"
  case groups = "GROUPS"
  case unread = "UNREAD"

  /// The string resource the filter is labelled with: the Android resource name, which is the raw
  /// value of its `L10nKey`.
  public var displayNameKey: String {
    switch self {
    case .all: "filter_all"
    case .messages: "filter_messages"
    case .groups: "filter_groups"
    case .unread: "filter_unread"
    }
  }
}

/// The result filters of the search screen. The raw value is the Kotlin name.
public enum SearchFilter: String, Sendable, Hashable, CaseIterable {
  case messages = "MESSAGES"
  case groups = "GROUPS"
  case people = "PEOPLE"

  /// The string resource the filter is labelled with: the Android resource name, which is the raw
  /// value of its `L10nKey`.
  public var displayNameKey: String {
    switch self {
    case .messages: "filter_messages"
    case .groups: "filter_groups"
    case .people: "filter_people"
    }
  }
}

/// The actions of the chat screen's own menu. The raw value is the Kotlin name. The Chats and
/// Whistles lists offer `ConversationAction`s instead.
public enum ChatMenuAction: String, Sendable, Hashable, CaseIterable {
  case chat = "CHAT"
  case mute = "MUTE"
  case unmute = "UNMUTE"
  case delete = "DELETE"
  /// In-conversation search; offered only by the chat screen's own menu.
  case search = "SEARCH"
}

/// What the chat menu modal shows.
public struct ChatMenuUiState: Sendable, Hashable {
  public var shouldShowModal: Bool
  public var selectedConversation: Conversation?
  public var shouldShowDeleteConfirmation: Bool

  public init(
    shouldShowModal: Bool = false,
    selectedConversation: Conversation? = nil,
    shouldShowDeleteConfirmation: Bool = false
  ) {
    self.shouldShowModal = shouldShowModal
    self.selectedConversation = selectedConversation
    self.shouldShowDeleteConfirmation = shouldShowDeleteConfirmation
  }
}
