/// Deletes the item of a view-once message once it has been looked at: its file, its picture and
/// the cache of both. The row stays as the "Opened" line. Safe to call again. nyx-android's
/// `ConsumeViewOnceUseCase`.
public struct ConsumeViewOnceUseCase: UseCase {
  private let lifetime: any MessageLifetimeRepository

  public init(lifetime: any MessageLifetimeRepository) {
    self.lifetime = lifetime
  }

  /// Deletes the item of the view-once message `messageId`.
  public func callAsFunction(_ messageId: String) async throws {
    try await lifetime.consumeViewOnce(messageId: messageId)
  }
}

/// Takes the one look at a received view-once photo or video. True goes to exactly one caller,
/// once; the viewer shows the item only on that answer and closes it out with
/// `ConsumeViewOnceUseCase` when it leaves.
public struct OpenViewOnceUseCase: UseCase {
  private let lifetime: any MessageLifetimeRepository

  public init(lifetime: any MessageLifetimeRepository) {
    self.lifetime = lifetime
  }

  /// Whether the caller has the look at the view-once message `messageId`.
  public func callAsFunction(_ messageId: String) async throws -> Bool {
    try await lifetime.openViewOnce(messageId: messageId) == .opened
  }
}
