/// How an upload's target is kept in `attachments.upload_url` (`docs/protocols/attachments.md`, "On
/// the device"), so the upload resumes after a process death: `relay <handle> <token>`, after
/// `mailbox ` when a mailbox was granted it. The port of nyx-android's
/// `data/attachments/transfer/UploadSession.kt`.
///
/// The column is in SQLCipher, like the blob key. A target is a capability, so it never reaches a
/// log, and it is cleared once the upload is complete: what stays then is the word `mailbox`, for an
/// object a mailbox uploaded.
enum UploadSession {
  private static let relayPrefix = Array("relay ".utf16)
  private static let separator = UInt16(UInt8(ascii: " "))
  private static let mailbox = "mailbox"
  private static let mailboxPrefix = Array("mailbox ".utf16)

  static func encode(_ target: BlobTarget, mailbox: Bool = false) -> String {
    switch target {
    case .relay(let handle, let token):
      (mailbox ? "mailbox " : "") + "relay " + handle + " " + token
    }
  }

  /// What an item keeps once its object is complete.
  static func complete(mailbox: Bool) -> String? { mailbox ? Self.mailbox : nil }

  /// Whether the grant `stored` is of, or was, a mailbox's.
  static func byMailbox(_ stored: String?) -> Bool {
    guard let stored else { return false }
    let units = Array(stored.utf16)
    return units.elementsEqual(Self.mailbox.utf16) || units.starts(with: mailboxPrefix)
  }

  /// The target `stored` names, or nil for no value or one this build cannot read. The prefixes
  /// and the separator are matched code unit for code unit, as Kotlin's `startsWith` and `split`
  /// match them.
  static func decode(_ stored: String?) -> BlobTarget? {
    guard let stored else { return nil }
    var units = Array(stored.utf16)[...]
    if units.starts(with: mailboxPrefix) { units = units.dropFirst(mailboxPrefix.count) }
    if units.starts(with: relayPrefix) {
      let parts = units.dropFirst(relayPrefix.count).split(
        separator: separator, omittingEmptySubsequences: false)
      guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
      return .relay(
        handle: String(decoding: parts[0], as: UTF16.self),
        token: String(decoding: parts[1], as: UTF16.self))
    }
    return nil
  }
}
