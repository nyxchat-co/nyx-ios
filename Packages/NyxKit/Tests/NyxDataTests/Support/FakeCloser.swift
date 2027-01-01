import Foundation
import NyxDomain

/// A closing that is its DID's name, for tests that need no key. A DID in `unsigned` gets none.
struct FakeCloser: Closer {
  private static let prefix = "closing:"

  var unsigned: Set<String> = []

  static func closing(_ did: String) -> Data { Data((prefix + did).utf8) }

  func sign(_ did: String) async throws -> Data? {
    unsigned.contains(did) ? nil : Self.closing(did)
  }

  func owner(of closing: Data) async throws -> String? {
    let text = String(decoding: closing, as: UTF8.self)
    guard text.hasPrefix(Self.prefix) else { return nil }
    return String(text.dropFirst(Self.prefix.count))
  }
}
