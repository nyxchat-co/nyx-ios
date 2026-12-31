/// What this phone alone calls a contact and draws them with: the user's own name for them and the
/// revision of the picture the user put on them. Neither is ever sent to the contact.
public struct ContactLocal: Sendable, Hashable, CustomStringConvertible {
  /// The user's own name for the contact, nil while there is none.
  public var nickname: String?
  /// The revision of the user's own picture of the contact, nil while there is none.
  public var pictureRev: Int64?

  public init(nickname: String? = nil, pictureRev: Int64? = nil) {
    self.nickname = nickname
    self.pictureRev = pictureRev
  }

  public var description: String { "ContactLocal(redacted)" }
}
