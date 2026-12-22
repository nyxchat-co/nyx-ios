import GRDB

/// The row of `account`: what the app keeps of its own account once the data keys are open, which
/// nothing on the lock screen needs (the display name and avatar the user chose, the DID the
/// mediator socket authenticates with). One row, `id` always 0, with each column set on its own
/// (`AccountStore`).
///
/// Its description names no value.
public struct AccountRecord: Codable, Hashable, Sendable, FetchableRecord,
  CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "account"

  public var displayName: String?
  public var avatar: String?
  public var mediatorDid: String?
  /// The revision of `displayName` as peers hold it: 0 until it is first changed.
  public var nameRev: Int64
  /// The revision of our picture as peers hold it: 0 until it is first set.
  public var avatarRev: Int64
  /// The seed the closed app's wake store derives its padding slots from, base64url; made once,
  /// never exported.
  public var wakePadSeed: String?

  public init(
    displayName: String? = nil, avatar: String? = nil, mediatorDid: String? = nil,
    nameRev: Int64 = 0, avatarRev: Int64 = 0, wakePadSeed: String? = nil
  ) {
    self.displayName = displayName
    self.avatar = avatar
    self.mediatorDid = mediatorDid
    self.nameRev = nameRev
    self.avatarRev = avatarRev
    self.wakePadSeed = wakePadSeed
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case displayName = "display_name"
    case avatar
    case mediatorDid = "mediator_did"
    case nameRev = "name_rev"
    case avatarRev = "avatar_rev"
    case wakePadSeed = "wake_pad_seed"
  }

  public var description: String { "AccountRecord()" }

  public var debugDescription: String { description }
}
