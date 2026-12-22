/// How far the history this device restored from an archive reaches: the time of the newest
/// message the archive held (epoch ms), `0` when it held none, and nothing on a device that never
/// restored.
///
/// A restore writes it once, and the ratchet sends it as the `have_until` of every `init
/// {restored}`: the peer resends what it sent after it. It is not read from the live messages,
/// which move on (a message sent or received after the restore is newer than the archive, and a
/// peer told so would never resend what the lost phone missed).
public protocol RestoredHistory: Sendable {
  /// The time the restore recorded, or nil on a device that never restored.
  ///
  /// - Throws: when the preferences cannot be read. A failed read is never nil: a restored
  ///   device that asked for history with no `have_until` would be taken for one that never
  ///   restored.
  func get() throws -> Int64?

  /// Stores `newestMs`, before this returns.
  func set(_ newestMs: Int64) throws

  /// Forgets the stored time, before this returns: a restore that is undone leaves none behind.
  func clear() throws
}
