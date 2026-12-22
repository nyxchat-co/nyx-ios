import Foundation
import NyxProtocol

/// The cross-implementation test vector shared with `navia-server` (`directory_fixture.json`): the
/// port of nyx-android's test `DirectoryFixture`, for the directory tests of NyxCore and NyxKit.
///
/// `Tests/Fixtures/directory_fixture.json` is nyx-android's
/// `app/src/test/resources/directory_fixture.json` byte for byte. Both the Rust signer and the two
/// clients verify against the same file, which is what makes "our canonical form matches theirs" a
/// fact rather than a hope. If a change needs the fixture regenerated, the Rust side has to be
/// updated first and the fixture copied over.
///
/// The file is read with the org.json port, as Android reads it with org.json.
public enum DirectoryFixture {
  public static let resource = "directory_fixture.json"

  public struct MissingMember: Error, CustomStringConvertible {
    public let name: String
    public var description: String { "directory_fixture.json has no \(name)" }
  }

  private static func root() throws -> JSONObject {
    try JSONObject(parsing: String(decoding: Fixtures.data(resource), as: UTF8.self))
  }

  /// `root.getString(name)` for a member that is a string.
  private static func string(_ name: String) throws -> String {
    guard let text = try root().opt(name)?.stringValue else { throw MissingMember(name: name) }
    return text
  }

  private static func object(_ name: String) throws -> JSONObject {
    guard let object = try root().optJSONObject(name) else { throw MissingMember(name: name) }
    return object
  }

  /// base64url public key of the development signing key.
  public static func publicKeyB64Url() throws -> String { try string("public_key_b64url") }

  /// `sig.key_id` the fixture was signed under; also the one trust anchor this build ships.
  public static func keyId() throws -> String { try string("key_id") }

  /// The full signed directory document, `sig` included.
  public static func directorySigned() throws -> JSONObject { try object("directory_signed") }

  /// The exact JCS bytes that were signed for the full document.
  public static func directoryCanonical() throws -> String {
    try string("directory_canonical_utf8")
  }

  public static func directorySignature() throws -> String { try string("directory_sig_b64url") }

  public static func directoryCanonicalSha256() throws -> String {
    try string("directory_canonical_sha256")
  }

  /// The signed single-entry document served by `GET /orgs/{id}`.
  public static func entrySigned() throws -> JSONObject { try object("entry_signed") }

  public static func entryCanonical() throws -> String { try string("entry_canonical_utf8") }

  public static func entrySignature() throws -> String { try string("entry_sig_b64url") }

  /// The full signed document as it would arrive over the wire: org.json's text of it, as
  /// Android's `toString()` writes it (`/` as `\/`).
  public static func directoryBody() throws -> String { try text(of: directorySigned()) }

  /// The single-entry document as it would arrive over the wire.
  public static func entryBody() throws -> String { try text(of: entrySigned()) }

  /// The full signed document with its first organisation changed by `mutate` after signing, as it
  /// would arrive over the wire: Android's `getJSONArray("orgs").getJSONObject(0).put(…)`.
  public static func directoryBody(mutatingFirstOrg mutate: (inout JSONObject) throws -> Void)
    throws -> String
  {
    var document = try directorySigned()
    guard let orgs = document.optJSONArray("orgs"), var first = orgs.optJSONObject(0) else {
      throw MissingMember(name: "directory_signed.orgs[0]")
    }
    try mutate(&first)
    var changed = JSONArray()
    changed.put(.object(first))
    for index in 1..<orgs.count { changed.put(orgs[index]) }
    document.put("orgs", changed)
    return try text(of: document)
  }

  /// `toString()` of `object`, which holds nothing org.json cannot write.
  public static func text(of object: JSONObject) throws -> String {
    guard let text = object.serialized() else { throw MissingMember(name: "a writable document") }
    return text
  }
}
