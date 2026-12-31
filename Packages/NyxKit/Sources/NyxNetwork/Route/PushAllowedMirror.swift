/// The last answer to "does the privacy level allow push", kept where a process that starts on a
/// locked phone can read it. The level itself sits in the Keychain, which such a process cannot
/// read. The mirror holds two flags and nothing that names a person: whether the level allows push,
/// and whether it is Standard.
public protocol PushAllowedMirror: Sendable {
  /// The last saved answer, or nil when none was saved or it cannot be read.
  func current() -> Bool?

  /// Saves the answer. A failed save of a "no" removes the file, so a stale "yes" never stays.
  func save(_ allowed: Bool)

  /// Whether the level was positively Standard when last saved. False when nothing was saved or it
  /// cannot be read.
  func isDirect() -> Bool

  /// Saves whether the level is Standard. A failed save removes the file, so a stale "yes" never
  /// stays.
  func saveDirect(_ direct: Bool)
}
