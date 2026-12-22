/// How an upload's target is kept in `attachments.upload_url` (`docs/protocols/attachments.md`, "On
/// the device"), so the upload resumes after a process death: `relay <handle> <token>`. The port of
/// nyx-android's `data/attachments/transfer/UploadSession.kt`.
///
/// The column is in SQLCipher, like the blob key. Its value is a capability, so it never reaches a
/// log, and it is cleared once the upload is complete.
enum UploadSession {
  private static let relayPrefix = Array("relay ".utf16)
  private static let separator = UInt16(UInt8(ascii: " "))

  static func encode(_ target: BlobTarget) -> String {
    switch target {
    case .relay(let handle, let token): "relay " + handle + " " + token
    }
  }

  /// The target `stored` names, or nil for no value or one this build cannot read. The prefixes
  /// and the separator are matched code unit for code unit, as Kotlin's `startsWith` and `split`
  /// match them.
  static func decode(_ stored: String?) -> BlobTarget? {
    guard let stored else { return nil }
    let units = Array(stored.utf16)
    if units.starts(with: relayPrefix) {
      let parts = units[relayPrefix.count...].split(
        separator: separator, omittingEmptySubsequences: false)
      guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
      return .relay(
        handle: String(decoding: parts[0], as: UTF16.self),
        token: String(decoding: parts[1], as: UTF16.self))
    }
    return nil
  }
}
