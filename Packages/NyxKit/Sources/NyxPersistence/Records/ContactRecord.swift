import GRDB

/// A row of `contacts`: nyx-android's `ContactEntity`,
/// a contact that can be picked for a chat.
///
/// The DID is unique (`index_contacts_did`), and the contacts are listed by name
/// (`index_contacts_display_name`).
public struct ContactRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
  public static let databaseTableName = "contacts"

  /// The id; a direct contact's is the id of the conversation it was derived from.
  public var id: String
  public var displayName: String
  /// The Decentralized Identifier the contact is reached at over DIDComm.
  public var did: String
  /// The name the user gave the contact on this phone, never sent on the wire; nil to use
  /// `displayName`.
  public var nickname: String?

  public init(id: String, displayName: String, did: String, nickname: String? = nil) {
    self.id = id
    self.displayName = displayName
    self.did = did
    self.nickname = nickname
  }

  /// The columns, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case id
    case displayName = "display_name"
    case did
    case nickname
  }
}
