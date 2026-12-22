import NyxDomain
import os

/// A `PendingGroupFrameBuffer` that keeps what it is asked to hold and release.
public final class RecordingPendingGroupFrames: PendingGroupFrameBuffer {
  /// One `hold(frame:from:wireId:)`.
  public struct Held: Equatable, Sendable {
    public let frame: String
    public let from: String
    public let wireId: String
  }

  private struct State {
    var held: [Held] = []
    var released: [String] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  public var held: [Held] { state.withLock { $0.held } }

  public var released: [String] { state.withLock { $0.released } }

  public func hold(frame: String, from: String, wireId: String) async throws {
    state.withLock { $0.held.append(Held(frame: frame, from: from, wireId: wireId)) }
  }

  public func release(groupId: String) async throws {
    state.withLock { $0.released.append(groupId) }
  }
}
