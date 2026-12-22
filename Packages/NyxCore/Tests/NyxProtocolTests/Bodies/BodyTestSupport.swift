import Foundation
import NyxFixtures
import Testing

@testable import NyxProtocol

/// A test that cannot go on: the reason is already recorded as an issue.
struct StopTest: Error {}

extension JSONObject {
  /// A copy with the member `name` set to `value`, in place when it is there: `put(name, value)`.
  func with(_ name: String, _ value: JSONValue) -> JSONObject {
    var copy = self
    copy[name] = value
    return copy
  }

  /// A copy without the member `name`: `remove(name)`.
  func without(_ name: String) -> JSONObject {
    var copy = self
    copy[name] = nil
    return copy
  }
}

/// `bytes` as unpadded base64url, by Foundation's encoder rather than the `Base64Url` under test:
/// `Base64.getUrlEncoder().withoutPadding()` in the Android tests.
func b64(_ bytes: some Sequence<UInt8>) -> String {
  Data(bytes).base64EncodedString()
    .replacingOccurrences(of: "+", with: "-")
    .replacingOccurrences(of: "/", with: "_")
    .replacingOccurrences(of: "=", with: "")
}

/// The bytes of the unpadded base64url `text`, by Foundation's decoder.
func unb64(_ text: String) -> Data? {
  var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(
    of: "_", with: "/")
  standard += String(repeating: "=", count: (4 - standard.count % 4) % 4)
  return Data(base64Encoded: standard)
}

/// The text of the body fixture `name`, as it is on disk.
func fixtureText(_ name: String) throws -> String {
  String(decoding: try Fixtures.data(name), as: UTF8.self)
}

/// The object the body fixture `name` holds.
func fixtureObject(_ name: String) throws -> JSONObject {
  try JSONObject.parseStrict(fixtureText(name))
}

/// The UTF-8 length of `text`: `text.toByteArray(Charsets.UTF_8).size`.
func utf8Size(_ text: String) -> Int {
  text.utf8.count
}

/// The UTF-8 length of `object` written compactly, which is the size Navia reports for a body that
/// holds no number written another way.
func compactSize(_ object: JSONObject) -> Int {
  utf8Size(object.compactText)
}
