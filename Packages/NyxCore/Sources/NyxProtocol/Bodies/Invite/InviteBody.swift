import NyxFoundation

/// The body of a 1:1 `invite` and of its `invite-accept` (`DIDCommType.invite`,
/// `.inviteAccept`): the QR code's nonce and the sender's display name, `ime` ("name" in Serbian).
///
/// nyx-android builds both in `InviteRepositoryImpl` (`sendInviteMessage`,
/// `acceptInvitationLocked`) and reads them in `ProcessIncomingInvitationUseCase` and
/// `ProcessInviteAcceptUseCase`, which read the same two members the same way.
public struct InviteBody: Sendable, Equatable {
  /// The display name a body without a usable one reads as.
  public static let unknownSender = "Unknown"

  /// The nonce of the QR code the invitation answers.
  public var nonce: String
  /// The sender's display name. Sent as the sender has it; read bounded (`decode(_:)`).
  public var name: String

  public init(nonce: String, name: String) {
    self.nonce = nonce
    self.name = name
  }

  /// `{"nonce", "ime"}`, in that order.
  public func encoded() -> JSONObject {
    JSONObject(["nonce": .string(nonce), "ime": .string(name)])
  }

  /// The invitation `body` carries, or nil when it is not an object or its nonce is blank.
  ///
  /// Both members read as `optString` reads them (`AndroidText.optString`). The name is text the
  /// peer chose and is shown in the accept modal and stored as the contact's name, so it is cut to
  /// `AppConstants.Invite.maxQRNameLength` UTF-16 units (an over-long name is a display problem,
  /// not an identity problem) and reads as `unknownSender` when that leaves it blank. The nonce is
  /// required; the use cases check `from` and `to` of the message beside it.
  public static func decode(_ body: JSONValue?) -> InviteBody? {
    guard let body = body?.objectValue else { return nil }
    let nonce = AndroidText.optString(body["nonce"]) ?? ""
    guard !AndroidText.isBlank(nonce) else { return nil }
    let name = AndroidText.prefix(
      AndroidText.optString(body["ime"]) ?? "",
      utf16Units: AppConstants.Invite.maxQRNameLength
    )
    return InviteBody(nonce: nonce, name: AndroidText.isBlank(name) ? unknownSender : name)
  }
}
