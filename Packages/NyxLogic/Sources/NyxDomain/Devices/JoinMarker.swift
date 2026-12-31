/// How far a join that has not ended got, as the disk has it.
public enum JoinStage: String, Sendable, CaseIterable {
  /// A code was shown. No main device has a pair with this device.
  case code
  /// A main device made the pair and may list this device; nothing of its account is here.
  case paired
  /// The account may be here, whole or in part.
  case filed
}

/// The mark of a join that has not ended, kept where it is read before the PIN. While it is there
/// this install is no linked device, whatever the setup flag and the key vault say: the join starts
/// over from the code. An install that never joined, one whose join is complete and one from a
/// version without the mark have none. A read that fails says nothing, so every call throws.
public protocol JoinMarker: Sendable {
  /// Nil when no join is pending.
  func stage() throws -> JoinStage?

  /// Written before this returns: the step the mark announces is taken only when it did.
  func mark(_ stage: JoinStage) throws

  /// Nothing of a join is left here.
  func clear() throws

  /// The join is complete: the mark goes.
  func finish() throws
}
