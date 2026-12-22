import NyxFoundation

/// The users contacted recently, for search.
public protocol RecentContactsRepository: Sendable {
  /// At most `limit` recent contacts, the most recently contacted first.
  ///
  /// Cold: each stream reads the store when it is iterated and yields again on every change,
  /// until the caller stops iterating.
  func getRecentContacts(limit: Int) -> AsyncThrowingStream<[RecentContact], any Error>

  /// Records that `userId` was contacted at `contactedAt`, in milliseconds since 1970, to update
  /// the recent contacts.
  func recordContactInteraction(userId: String, contactedAt: Int64) async throws

  /// At most `limit` people whose name or username matches `query`.
  ///
  /// Cold: each stream reads the store when it is iterated and yields again on every change,
  /// until the caller stops iterating.
  func searchPeople(query: String, limit: Int) -> AsyncThrowingStream<[RecentContact], any Error>
}

extension RecentContactsRepository {
  /// `getRecentContacts(limit:)` with Android's default limit, 10.
  public func getRecentContacts() -> AsyncThrowingStream<[RecentContact], any Error> {
    getRecentContacts(limit: 10)
  }

  /// `recordContactInteraction(userId:contactedAt:)` at the wall clock's time.
  public func recordContactInteraction(userId: String) async throws {
    try await recordContactInteraction(
      userId: userId, contactedAt: SystemClock().currentTimeMillis)
  }

  /// `searchPeople(query:limit:)` with Android's default limit, 20.
  public func searchPeople(query: String) -> AsyncThrowingStream<[RecentContact], any Error> {
    searchPeople(query: query, limit: 20)
  }
}
