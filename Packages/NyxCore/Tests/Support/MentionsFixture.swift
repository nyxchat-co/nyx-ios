import CryptoKit
import Foundation
import NyxProtocol

/// The mentions' shared vectors (`mentions_fixture.json`), for the tests of NyxCore and NyxLogic.
///
/// The file is nyx-android's `app/src/test/resources/mentions_fixture.json` byte for byte, which
/// its reference script (`mentions_fixture_generator.py`) writes independently of either app. It
/// is read with the strict reader, so a `3.0` and a `3` stay apart.
public enum MentionsFixture {
  public static let resource = "mentions_fixture.json"

  /// The SHA-256 of the file as `PROVENANCE.md` pins it.
  public static let pinnedSha256 =
    "6487ff705ce4c9bba9d52a3e9f373931e25f991917ced01aabe515fc3e4ba4b6"

  public struct Unreadable: Error {}

  public static func sha256() throws -> String {
    SHA256.hash(data: try Fixtures.data(resource)).map { String(format: "%02x", $0) }.joined()
  }

  /// The vectors of the list `name`.
  public static func vectors(_ name: String) throws -> [JSONObject] {
    let text = String(decoding: try Fixtures.data(resource), as: UTF8.self)
    guard let list = try? JSONValue.parseStrict(text).objectValue?.optJSONArray(name) else {
      throw Unreadable()
    }
    return list.indices.compactMap { list.optJSONObject($0) }
  }

  /// The mentions a well formed list holds.
  public static func mentions(_ value: JSONValue?) -> [Mention] {
    guard let list = value?.arrayValue else { return [] }
    return list.indices.compactMap { index in
      guard let entry = list.optJSONObject(index), let start = entry.opt("start")?.integerValue,
        let len = entry.opt("len")?.integerValue, let did = entry.opt("did")?.stringValue
      else { return nil }
      return Mention(start: Int(start), len: Int(len), did: did)
    }
  }
}
