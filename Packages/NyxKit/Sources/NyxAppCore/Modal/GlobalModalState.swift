import CoreGraphics
import Foundation
import NyxDomain
import NyxL10n

/// The invite sheet that names a contact (`InviteConnectionModal`): nyx-android's
/// `InviteModalState`.
public struct InviteModalState: Sendable {
  public var isVisible = false
  public var contactName = ""
  public var profileInitials = ""
  public var isLoading = false
  /// The key of the last try's error, Android's `@StringRes error`.
  public var error: L10nKey?
  /// The attempts the QR code's generation took, which the error's text names.
  public var errorAttempts: Int?
  public var qrCode: CGImage?
  public var qrData: String?
  /// Whether the sheet names a contact the QR scanner found, which hands the name back to the
  /// scanner instead of generating a code.
  public var isQrScanMode = false

  public init() {}
}

/// The modal that says the code the scanner read is a contact's whose chat already exists, and
/// offers to open it: nyx-android's `ContactExistsModalState`. A camera scan also offers to say
/// that the code was read in person (`canVerify`). The description names the type only.
public struct ContactExistsModalState: Sendable, Hashable, CustomStringConvertible {
  public var isVisible = false
  public var conversationId = ""
  public var contactName = ""
  public var canVerify = false

  public init(
    isVisible: Bool = false, conversationId: String = "", contactName: String = "",
    canVerify: Bool = false
  ) {
    self.isVisible = isVisible
    self.conversationId = conversationId
    self.contactName = contactName
    self.canVerify = canVerify
  }

  public var description: String { "ContactExistsModalState" }
}

/// The sheet that asks to accept a connection invitation: nyx-android's
/// `AcceptInvitationModalState`.
public struct AcceptInvitationModalState: Sendable, Hashable {
  public var isVisible = false
  public var invitation: ConnectionInvitation?
  public var profileInitials = ""
  public var isLoading = false
  public var error: L10nKey?

  public init(
    isVisible: Bool = false,
    invitation: ConnectionInvitation? = nil,
    profileInitials: String = "",
    isLoading: Bool = false,
    error: L10nKey? = nil
  ) {
    self.isVisible = isVisible
    self.invitation = invitation
    self.profileInitials = profileInitials
    self.isLoading = isLoading
    self.error = error
  }
}

/// The sheet that names a new group.
public struct CreateGroupModalState: Sendable, Hashable {
  public var isVisible = false
  public var groupName = ""
  public var profileInitials = ""
  /// The picture chosen for the group, made into a JPEG; it is set as the group's picture once
  /// the group exists. Nil keeps the initials.
  public var pictureJpeg: Data?
  public var isLoading = false
  public var error: L10nKey?
  /// The group whose members the new one starts with, our contacts among them, or nil for any new
  /// group.
  public var sameMembersAs: String?

  public init() {}
}

/// The sheet that asks to join a group a contact invited us to: nyx-android's
/// `GroupInviteModalState`.
public struct GroupInviteModalState: Sendable, Hashable {
  public var isVisible = false
  public var invite: IncomingGroupInvite?
  public var inviteId = ""
  public var profileInitials = ""
  public var isLoading = false
  public var error: L10nKey?

  public init() {}
}

/// The initials a modal's avatar shows for `name`: Android's `generateInitials`. The first letters
/// of the first two words, or the first two letters of a single word, upper-cased; one letter for
/// a one-letter name; nothing for a blank one. Words are split at runs of white space, Android's
/// `\s+`, which matches Unicode's White_Space.
func generateInitials(_ name: String) -> String {
  if KotlinText.isBlank(name) { return "" }
  let words = KotlinText.trim(name).split(whereSeparator: \.isWhitespace)
  if words.count >= 2, let first = words[0].first, let second = words[1].first {
    return String(first).uppercased() + String(second).uppercased()
  }
  if words.count == 1 {
    return String(words[0].prefix(2)).uppercased()
  }
  return ""
}

extension InvitationRejectionReason {
  /// The text of a refused accept: Android's `toMessageRes()`. An unsolicited invitation, a
  /// mismatched one and one another scan already accepted read the same, so the text does not
  /// tell which pairwise DIDs are live.
  var messageKey: L10nKey {
    switch self {
    case .unknownNonce, .didMismatch, .anotherScanAccepted, .codeDeclined,
      .codeAnotherRequest, .requesterGone:
      .inviteErrorNoLongerValid
    case .expired: .inviteErrorExpired
    }
  }
}
