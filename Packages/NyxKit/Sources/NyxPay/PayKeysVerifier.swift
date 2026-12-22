import Foundation
import Navia
import NyxProtocol

/// What the signed keys document says, after its signature, version and expiry were checked.
///
/// `PayKeys` is a record of strings and bytes the Navia library hands over by value.
struct PayKeysDocument: @unchecked Sendable {
  let json: String
  let keys: PayKeys
  /// The directory key the signature verified under, which the blinding call checks again.
  let directoryKey: Data

  func lists(epoch: String) -> Bool {
    keys.keys.contains { $0.epoch == epoch }
  }
}

/// Checks a keys document against the directory keys this build trusts, through the Navia
/// library. The mediator and the issuer hand out the same document, and neither can sign one: the
/// signing key is offline.
struct PayKeysVerifier: Sendable {
  private let directoryKeys: [Data]

  init(directoryKeys: [Data] = Self.trustedDirectoryKeys()) {
    self.directoryKeys = directoryKeys
  }

  static func trustedDirectoryKeys() -> [Data] {
    DirectoryTrustAnchors.knownKeyIds().compactMap(DirectoryTrustAnchors.publicKey(for:))
  }

  /// The document in `json` when one trusted key signed it, its version is not below
  /// `minVersion` and `now` (Unix seconds) is before its `expires_at`.
  ///
  /// - Throws: the error of the last key tried, or `PayError.NotSigned` when there is none.
  func verify(json: String, minVersion: UInt64, now: Int64) throws -> PayKeysDocument {
    var failure: any Error = PayError.NotSigned(message: "no trusted key")
    for key in directoryKeys {
      do {
        let keys = try payVerifyKeysDocument(
          json: json, directoryPublicKey: key, minVersion: minVersion, now: now)
        return PayKeysDocument(json: json, keys: keys, directoryKey: key)
      } catch let error as PayError where error.isNotSigned {
        failure = error
      } catch {
        // A signature that verified and a document that did not pass: no other key changes that
        throw error
      }
    }
    throw failure
  }
}

extension PayError {
  fileprivate var isNotSigned: Bool {
    if case .NotSigned = self { return true }
    return false
  }
}
