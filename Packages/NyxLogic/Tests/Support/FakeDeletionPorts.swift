import Foundation
import NyxDomain
import os

/// An in-memory `MessageDeletionRepository`, recorded and stubbed as
/// `FakeControlOutboxRepository`.
public final class FakeMessageDeletionRepository: MessageDeletionRepository {
  /// One call, with its arguments.
  public enum Call: Sendable, Hashable {
    case applyDelete(conversationId: String, authorDid: String, wireIds: [String])
    case deleteForMe(conversationId: String, messageIds: [String])
    case deleteForEveryone(conversationId: String, messageIds: [String])
    case applyDeleteAllFrom(conversationId: String, authorDid: String)
    case leftoversOf(conversationId: String)
    case clearLeftovers(
      conversationId: String, leftovers: ConversationLeftovers, withdrawNotifications: Bool)
  }

  /// What each member answers.
  public struct Stubs: Sendable {
    public var applyDelete:
      @Sendable (_ conversationId: String, _ authorDid: String, _ wireIds: [String]) async throws
        -> RemoteDeleteResult = { _, _, _ in RemoteDeleteResult(erased: 0, tombstoned: 0) }
    public var deleteForMe:
      @Sendable (_ conversationId: String, _ messageIds: [String]) async throws
        -> DeleteForMeResult = { _, ids in DeleteForMeResult(removed: ids.count, kept: 0) }
    public var deleteForEveryone:
      @Sendable (_ conversationId: String, _ messageIds: [String]) async throws -> Int = { _, ids in
        ids.count
      }
    public var applyDeleteAllFrom:
      @Sendable (_ conversationId: String, _ authorDid: String) async throws -> RemoteDeleteResult =
        { _, _ in RemoteDeleteResult(erased: 0, tombstoned: 0) }
    public var leftoversOf:
      @Sendable (_ conversationId: String) async throws -> ConversationLeftovers = { _ in
        ConversationLeftovers(blobIds: [], hadUnread: false)
      }
  }

  private struct State: Sendable {
    var calls: [Call] = []
    var stubs = Stubs()
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// Every call so far, in the order it was made.
  public var calls: [Call] { state.withLock { $0.calls } }

  /// Changes the stubs; calls made from then on answer with the new ones.
  public func stub(_ update: (inout Stubs) -> Void) {
    state.withLockUnchecked { update(&$0.stubs) }
  }

  private func record<Stub>(_ call: Call, _ stub: (Stubs) -> Stub) -> Stub {
    state.withLockUnchecked { state in
      state.calls.append(call)
      return stub(state.stubs)
    }
  }

  public func applyDelete(conversationId: String, authorDid: String, wireIds: [String])
    async throws -> RemoteDeleteResult
  {
    try await record(
      .applyDelete(conversationId: conversationId, authorDid: authorDid, wireIds: wireIds),
      \.applyDelete)(conversationId, authorDid, wireIds)
  }

  public func deleteForMe(conversationId: String, messageIds: [String]) async throws
    -> DeleteForMeResult
  {
    try await record(
      .deleteForMe(conversationId: conversationId, messageIds: messageIds), \.deleteForMe)(
        conversationId, messageIds)
  }

  public func deleteForEveryone(conversationId: String, messageIds: [String]) async throws -> Int {
    try await record(
      .deleteForEveryone(conversationId: conversationId, messageIds: messageIds),
      \.deleteForEveryone)(conversationId, messageIds)
  }

  public func applyDeleteAllFrom(conversationId: String, authorDid: String) async throws
    -> RemoteDeleteResult
  {
    try await record(
      .applyDeleteAllFrom(conversationId: conversationId, authorDid: authorDid),
      \.applyDeleteAllFrom)(conversationId, authorDid)
  }

  public func leftoversOf(conversationId: String) async throws -> ConversationLeftovers {
    try await record(.leftoversOf(conversationId: conversationId), \.leftoversOf)(conversationId)
  }

  public func clearLeftovers(
    conversationId: String, leftovers: ConversationLeftovers, withdrawNotifications: Bool
  ) async {
    state.withLockUnchecked {
      $0.calls.append(
        .clearLeftovers(
          conversationId: conversationId, leftovers: leftovers,
          withdrawNotifications: withdrawNotifications))
    }
  }
}
