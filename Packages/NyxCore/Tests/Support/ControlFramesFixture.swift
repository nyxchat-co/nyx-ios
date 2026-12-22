import CryptoKit
import Foundation
import NyxProtocol

/// The control frames' shared vectors (`control_frames_fixture.json`), for the tests of NyxCore and
/// NyxLogic.
///
/// `Tests/Fixtures/control_frames_fixture.json` is nyx-android's
/// `app/src/test/resources/control_frames_fixture.json` byte for byte, which its reference script
/// (`control_frames_fixture_generator.py`) writes independently of either app. The SPA reuses the
/// same file, and `docs/protocols/whistles.md` pins its hash. The file is read with the org.json
/// port, as Android reads it with org.json.
public enum ControlFramesFixture {
  public static let resource = "control_frames_fixture.json"

  /// The SHA-256 of the file as `docs/protocols/whistles.md` pins it.
  public static let pinnedSha256 =
    "0705dcff7ddb48bddea69c0f7da0e3edbb6963f76e6903e0defe9e23c2a96d39"

  public struct MissingMember: Error, CustomStringConvertible {
    public let name: String
    public var description: String { "control_frames_fixture.json has no \(name)" }
  }

  /// One entry of `frames`: a frame body as the ratchet inner message carries it, whether a
  /// receiver reads it, and what it reads.
  public struct Frame: Sendable {
    public let name: String
    public let type: String
    public let body: JSONObject
    public let isValid: Bool
    /// What a receiver reads, with `null` members as written; nil for a frame that is dropped.
    public let expect: JSONObject?
  }

  /// The SHA-256 of the file's bytes, in lower-case hex.
  public static func sha256() throws -> String {
    SHA256.hash(data: try Fixtures.data(resource)).map { String(format: "%02x", $0) }.joined()
  }

  public static func root() throws -> JSONObject {
    try JSONObject(parsing: String(decoding: Fixtures.data(resource), as: UTF8.self))
  }

  /// The object members of the array `section`, in the fixture's order.
  public static func entries(_ section: String) throws -> [JSONObject] {
    guard let array = try root().optJSONArray(section) else { throw MissingMember(name: section) }
    return try (0..<array.count).map { index in
      guard let entry = array.optJSONObject(index) else {
        throw MissingMember(name: "\(section)[\(index)]")
      }
      return entry
    }
  }

  /// The member `name` of the object `section`.
  public static func object(_ section: String) throws -> JSONObject {
    guard let object = try root().optJSONObject(section) else {
      throw MissingMember(name: section)
    }
    return object
  }

  /// Every entry of `frames`.
  public static func frames() throws -> [Frame] {
    try entries("frames").map { entry in
      guard let name = entry.opt("name")?.stringValue, let type = entry.opt("type")?.stringValue,
        let body = entry.optJSONObject("body"), case .bool(let valid)? = entry.opt("valid")
      else { throw MissingMember(name: "a frame's name, type, body or valid") }
      return Frame(
        name: name, type: type, body: body, isValid: valid, expect: entry.optJSONObject("expect"))
    }
  }

  /// `object` without its `null` members: what a body writes for a member a frame leaves out.
  public static func withoutNulls(_ object: JSONObject) -> JSONObject {
    var kept = JSONObject()
    for (name, value) in object.entries where value != .null {
      kept[name] = value
    }
    return kept
  }
}
