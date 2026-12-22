/// The last answer to "does the privacy level allow push", kept where a process that starts on a
/// locked phone can read it. The level itself sits in the Keychain, which such a process cannot
/// read. The mirror holds one flag and nothing that names a person.
public protocol PushAllowedMirror: Sendable {
  /// The last saved answer, or nil when none was saved or it cannot be read.
  func current() -> Bool?

  /// Saves the answer. A failed save of a "no" removes the file, so a stale "yes" never stays.
  func save(_ allowed: Bool)
}
