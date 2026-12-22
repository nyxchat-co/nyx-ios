/// Makes the tag of the secret code under the data keys the key vault holds: nyx-android's
/// `HiddenCodeTagger`. The code is never stored: a row holds `tag(salt, code)`, and a candidate
/// matches when its tag is equal.
public protocol HiddenCodeTagger: Sendable {
  /// `HMAC-SHA256(HKDF-SHA256(data keys, "nyx-hidden-code-v1"), salt || code)`, or nil while no
  /// keys are held (a locked app, or the keys a duress unlock destroyed). The caller wipes it.
  func hiddenCodeTag(salt: [UInt8], code: [UInt8]) -> [UInt8]?
}
