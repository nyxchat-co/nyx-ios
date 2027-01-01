import NyxDomain
import os

/// `RelinkService` over what a test puts in it, whatever the level is.
public final class FakeRelinkService: RelinkService, RelinkOnRaise {
  private struct State {
    var linkedBelow = RelinkNeed()
    var unreadable = false
    var kept: [String] = []
    var owed: [String] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init(_ linkedBelow: RelinkNeed = RelinkNeed()) {
    set(linkedBelow)
  }

  /// The ids `keep` was given.
  public var kept: [String] { state.withLock { $0.kept } }

  /// The ids a change of the level was given to unlink.
  public var owed: [String] { state.withLock { $0.owed } }

  public func owe(_ ids: [String]) async throws {
    state.withLock { $0.owed += ids }
  }

  public func finish() async throws {}

  public func set(_ linkedBelow: RelinkNeed) {
    state.withLock { $0.linkedBelow = linkedBelow }
  }

  public func failReads() {
    state.withLock { $0.unreadable = true }
  }

  public func need() async throws -> RelinkNeed {
    struct Unreadable: Error {}
    let (need, unreadable) = state.withLock { ($0.linkedBelow, $0.unreadable) }
    if unreadable { throw Unreadable() }
    return need
  }

  public func atMaximum() async throws -> RelinkNeed {
    try await need()
  }

  public func unasked() async throws -> [RelinkDevice] {
    let kept = kept
    return try await need().devices.filter { !kept.contains($0.id) }
  }

  public func keep(_ ids: [String]) async throws {
    state.withLock { $0.kept += ids }
  }
}
