/// The device epoch: milliseconds since 1970 that order this install against an older phone
/// holding the same account.
///
/// A restore sets it to `max(now, archived epoch + 1)`, and the mediator closes any connection that
/// presents a lower one. The connection AUTH reads it from here. iOS has no restore or transfer
/// yet, so nothing sets it and no AUTH carries one.
public protocol DeviceEpochRepository: Sendable {
  /// The stored epoch, or nil on an install that never restored (the AUTH then sends none).
  ///
  /// - Throws: when the preferences cannot be read. A failed read is never nil: an AUTH built
  ///   without the epoch of an install that has one would go out as a phone that never restored.
  func get() throws -> Int64?

  /// Stores `epoch`, before this returns.
  func set(_ epoch: Int64) throws

  /// Forgets the stored epoch, before this returns: a restore that is undone leaves none behind.
  func clear() throws
}
