/// What the contact screen shows about the security of a direct chat: whether it is `verified` and,
/// for the Advanced section, the `digits` both devices show for the pair and the `link` to send.
///
/// The description names whether the chat is verified only: the digits and the link are derived
/// from the DIDs, and the name is the contact's.
public struct ContactSecurity: Sendable, Equatable, CustomStringConvertible {
  /// The name the chat shows: the user's nickname for the contact, else the name they chose.
  public var contactName: String
  /// The user's own name for the contact, nil while there is none.
  public var nickname: String?
  /// The name the contact chose.
  public var theirName: String
  public var verified: Bool
  /// The 60 digits of `ContactFingerprint.digits`, the same on both devices.
  public var digits: String
  /// The verification link of `VerifyLinkCodec`, from this device to the contact.
  public var link: String
  /// The picture the contact set, nil when there is none.
  public var picture: AttachmentImageRef?

  public init(
    contactName: String, nickname: String? = nil, theirName: String? = nil, verified: Bool,
    digits: String, link: String, picture: AttachmentImageRef? = nil
  ) {
    self.contactName = contactName
    self.nickname = nickname
    self.theirName = theirName ?? contactName
    self.verified = verified
    self.digits = digits
    self.link = link
    self.picture = picture
  }

  /// `digits` as the twelve groups of five it is read in.
  public var digitGroups: [String] {
    stride(from: 0, to: digits.count, by: 5).map { start in
      let from = digits.index(digits.startIndex, offsetBy: start)
      return String(digits[from...].prefix(5))
    }
  }

  public var description: String { "ContactSecurity(verified=\(verified))" }
}

/// The kept direct chat `conversationId` that a code's recognition tags named, with the contact's
/// `contactName`. The description names the type only, as the name is the contact's.
public struct KnownChat: Sendable, Hashable, CustomStringConvertible {
  public var conversationId: String
  public var contactName: String

  public init(conversationId: String, contactName: String) {
    self.conversationId = conversationId
    self.contactName = contactName
  }

  public var description: String { "KnownChat" }
}

/// What a verification link says about the chats of this device.
public enum LinkMatch: Sendable, Equatable {
  /// It is the contact's link for the chat `conversationId`, with `contactName`.
  case match(conversationId: String, contactName: String)

  /// It is a link this device made for a contact: the contact is the one to open it.
  case own

  /// It matches no active direct chat.
  case none
}
