/// A contact that can be picked to start a chat, as the New Contact screen lists it.
public struct Contact: Sendable, Hashable {
  public var id: String
  public var displayName: String
  public var avatarUrl: String?
  public var isSelected: Bool

  public init(id: String, displayName: String, avatarUrl: String?, isSelected: Bool = false) {
    self.id = id
    self.displayName = displayName
    self.avatarUrl = avatarUrl
    self.isSelected = isSelected
  }
}

/// The contacts whose names start with `letter`, as the New Contact screen groups them.
public struct ContactGroup: Sendable, Hashable {
  public var letter: String
  public var contacts: [Contact]

  public init(letter: String, contacts: [Contact]) {
    self.letter = letter
    self.contacts = contacts
  }
}

/// The three tabs of the New Contact screen. The raw value is the Kotlin name.
public enum ContactFilter: String, Sendable, Hashable, CaseIterable {
  case contacts = "CONTACTS"
  case scanCode = "SCAN_CODE"
  case generateCode = "GENERATE_CODE"
}

/// Someone recently contacted, as search lists them.
public struct RecentContact: Sendable, Hashable {
  public var userId: String
  /// The id of the direct chat with the person, which colours their generated avatar.
  public var conversationId: String
  public var displayName: String
  public var avatarUrl: String?
  public var lastContactedAt: Int64

  public init(
    userId: String, conversationId: String, displayName: String, avatarUrl: String?,
    lastContactedAt: Int64
  ) {
    self.userId = userId
    self.conversationId = conversationId
    self.displayName = displayName
    self.avatarUrl = avatarUrl
    self.lastContactedAt = lastContactedAt
  }
}
