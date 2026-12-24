import NyxDomain

/// `DatabaseLock` over the session's database, which is built lazily: opening it builds the
/// session's graph first, and closing it does nothing while the graph was never built, so a lock
/// before the first PIN builds no stores. nyx-android's `SessionOpenHelper` is its one
/// implementation, bound the same way.
///
/// Both calls run off the main actor (`@concurrent`): opening derives six SQLCipher keys, and
/// closing waits for a connection.
final class SessionDatabaseLock: DatabaseLock {
  private let open: @Sendable (Bool, @escaping @Sendable () -> Void) async throws -> Void
  private let isOpened: @Sendable () -> Bool
  private let close: @Sendable () async -> Void

  /// - Parameters:
  ///   - open: Opens the session's database, building the session's graph when it is not built.
  ///   - isOpened: Whether the session's graph is built.
  ///   - close: Closes the session's database for the lock.
  init(
    open: @escaping @Sendable (Bool, @escaping @Sendable () -> Void) async throws -> Void,
    isOpened: @escaping @Sendable () -> Bool,
    close: @escaping @Sendable () async -> Void
  ) {
    self.open = open
    self.isOpened = isOpened
    self.close = close
  }

  @concurrent
  func openForSession(mustExist: Bool, onDamaged: @escaping @Sendable () -> Void) async throws {
    try await open(mustExist, onDamaged)
  }

  @concurrent
  func closeForLock() async {
    guard isOpened() else { return }
    await close()
  }
}
