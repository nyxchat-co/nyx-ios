import Foundation
import NyxDomain
import os

/// An in-memory `ForwardAttachmentRepository`, recorded and stubbed as `FakeMessageDeletionRepository`.
/// Unstubbed, every message can be forwarded and is stored as it was handed over.
public final class FakeForwardAttachmentRepository: ForwardAttachmentRepository {
  /// One call, with its arguments.
  public enum Call: Sendable, Hashable {
    case isForwardable(messageId: String)
    case createForward(Message, sourceMessageId: String)
  }

  /// What each member answers.
  public struct Stubs: Sendable {
    public var isForwardable: @Sendable (_ messageId: String) async throws -> Bool = { _ in true }
    public var createForward:
      @Sendable (_ message: Message, _ sourceMessageId: String) async throws -> Message? = { m, _ in
        m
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

  public func isForwardable(messageId: String) async throws -> Bool {
    let answer = state.withLockUnchecked { state in
      state.calls.append(.isForwardable(messageId: messageId))
      return state.stubs.isForwardable
    }
    return try await answer(messageId)
  }

  public func createForward(_ message: Message, sourceMessageId: String) async throws -> Message? {
    let answer = state.withLockUnchecked { state in
      state.calls.append(.createForward(message, sourceMessageId: sourceMessageId))
      return state.stubs.createForward
    }
    return try await answer(message, sourceMessageId)
  }
}
