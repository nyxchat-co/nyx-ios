import CryptoKit
import Foundation
import NyxDomain

/// Whose blinded request is pending for an epoch, kept as the hash of the request bytes with the
/// credential's kind and value in the encrypted preferences, so one request is never sent under two
/// credentials and a tag left by another request never matches.
struct PayRequestOwner: Sendable {
  private static let prefix = "pay_pending_owner_"

  private let preferences: any AutoDownloadPreferences

  init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
  }

  /// Whether the pending `request` of `epoch` was blinded for `credential`. A request with no tag
  /// counts as foreign.
  func owns(_ credential: PayCredential, epoch: String, request: Data) -> Bool {
    ((try? preferences.getString(Self.prefix + epoch)) ?? nil)
      == Self.tag(of: credential, request: request)
  }

  func set(_ credential: PayCredential, epoch: String, request: Data) throws {
    try preferences.putString(Self.prefix + epoch, Self.tag(of: credential, request: request))
  }

  func clear(epoch: String) {
    try? preferences.putString(Self.prefix + epoch, "")
  }

  static func tag(of credential: PayCredential, request: Data) -> String {
    var bytes = request
    bytes.append(Data(credential.kind.utf8))
    bytes.append(0)
    bytes.append(Data(credential.value.utf8))
    return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
  }
}
