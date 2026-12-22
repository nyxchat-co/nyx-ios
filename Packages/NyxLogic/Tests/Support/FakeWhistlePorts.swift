import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import os

// In-memory fakes of the whistle repositories. Each records its calls in `calls` and answers with
// its stubs in `Stubs`, which a test replaces through `stub(_:)`.

// MARK: - WhistleRepository

/// An in-memory `WhistleRepository`.
///
/// Unstubbed, an open or a close fails naming the member, an accept, a close or a rebind changes
/// nothing (`unchanged`), and no whistle DID is live.
public final class FakeWhistleRepository: WhistleRepository {
  public enum Call: Hashable, Sendable {
    case openWhistle(orgId: String, expectedDid: String, firstMessage: String)
    case closeWhistle(conversationId: String, reason: WhistleCloseReason)
    case eraseAtOrganisation(conversationId: String)
    case handleWhistleAccept(messageJson: String)
    case handleWhistleBusy(messageJson: String)
    case handleWhistleClose(messageJson: String)
    case handleWhistleRebind(messageJson: String)
    case linkedWhistles
    case onLinkUp(whistleDid: String)
  }

  public struct Stubs: Sendable {
    public var openWhistle:
      @Sendable (
        _ orgId: String, _ expectedDid: String, _ firstMessage: String
      ) async -> AppResult<String> = { _, _, _ in
        .error(AppError.generalError(message: "openWhistle is not stubbed"))
      }
    public var closeWhistle:
      @Sendable (_ conversationId: String, _ reason: WhistleCloseReason) async -> AppResult<Void> =
        { _, _ in .error(AppError.generalError(message: "closeWhistle is not stubbed")) }
    public var eraseAtOrganisation: @Sendable (_ conversationId: String) async -> AppResult<Void> =
      {
        _ in .error(AppError.generalError(message: "eraseAtOrganisation is not stubbed"))
      }
    public var handleWhistleAccept:
      @Sendable (_ messageJson: String) async throws -> WhistleInboundResult = { _ in .unchanged }
    public var handleWhistleBusy:
      @Sendable (_ messageJson: String) async throws -> WhistleInboundResult = { _ in .unchanged }
    public var handleWhistleClose:
      @Sendable (_ messageJson: String) async throws -> WhistleInboundResult = { _ in .unchanged }
    public var handleWhistleRebind:
      @Sendable (_ messageJson: String) async throws -> WhistleInboundResult = { _ in .unchanged }
    public var linkedWhistles: @Sendable () async throws -> [LinkedWhistle] = { [] }
    public var onLinkUp: @Sendable (_ whistleDid: String) async throws -> Void = { _ in }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func openWhistle(
    orgId: String, expectedDid: String, firstMessage: String
  ) async -> AppResult<String> {
    let call = Call.openWhistle(
      orgId: orgId, expectedDid: expectedDid, firstMessage: firstMessage)
    return await state.record(call, \.openWhistle)(orgId, expectedDid, firstMessage)
  }

  public func closeWhistle(conversationId: String, reason: WhistleCloseReason) async
    -> AppResult<Void>
  {
    await state.record(
      .closeWhistle(conversationId: conversationId, reason: reason), \.closeWhistle)(
        conversationId, reason)
  }

  public func eraseAtOrganisation(conversationId: String) async -> AppResult<Void> {
    await state.record(
      .eraseAtOrganisation(conversationId: conversationId), \.eraseAtOrganisation)(conversationId)
  }

  public func handleWhistleAccept(messageJson: String) async throws -> WhistleInboundResult {
    try await state.record(.handleWhistleAccept(messageJson: messageJson), \.handleWhistleAccept)(
      messageJson)
  }

  public func handleWhistleBusy(messageJson: String) async throws -> WhistleInboundResult {
    try await state.record(.handleWhistleBusy(messageJson: messageJson), \.handleWhistleBusy)(
      messageJson)
  }

  public func busyRetryAt(conversationId: String) -> AsyncStream<Int64?> {
    AsyncStream { $0.finish() }
  }

  public func handleWhistleClose(messageJson: String) async throws -> WhistleInboundResult {
    try await state.record(.handleWhistleClose(messageJson: messageJson), \.handleWhistleClose)(
      messageJson)
  }

  public func handleWhistleRebind(messageJson: String) async throws -> WhistleInboundResult {
    try await state.record(.handleWhistleRebind(messageJson: messageJson), \.handleWhistleRebind)(
      messageJson)
  }

  public func onLinkUp(whistleDid: String) async throws {
    try await state.record(.onLinkUp(whistleDid: whistleDid), \.onLinkUp)(whistleDid)
  }

  public func linkedWhistles() async throws -> [LinkedWhistle] {
    try await state.record(.linkedWhistles, \.linkedWhistles)()
  }
}

// MARK: - OrgDirectoryRepository

/// An in-memory `OrgDirectoryRepository`.
///
/// Unstubbed, the directory stream yields nil and ends, and a refresh or a lookup fails naming the
/// member.
public final class FakeOrgDirectoryRepository: OrgDirectoryRepository {
  public enum Call: Hashable, Sendable {
    case observeDirectory
    case refresh(force: Bool)
    case getOrganization(id: String)
  }

  public struct Stubs: Sendable {
    public var observeDirectory: @Sendable () -> AsyncStream<OrgDirectory?> = {
      AsyncStream { continuation in
        continuation.yield(nil)
        continuation.finish()
      }
    }
    public var refresh: @Sendable (_ force: Bool) async -> AppResult<OrgDirectory> = { _ in
      .error(AppError.generalError(message: "refresh is not stubbed"))
    }
    public var getOrganization: @Sendable (_ id: String) async -> AppResult<Organization> = { _ in
      .error(AppError.generalError(message: "getOrganization is not stubbed"))
    }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func observeDirectory() -> AsyncStream<OrgDirectory?> {
    state.record(.observeDirectory, \.observeDirectory)()
  }

  public func refresh(force: Bool) async -> AppResult<OrgDirectory> {
    await state.record(.refresh(force: force), \.refresh)(force)
  }

  public func getOrganization(id: String) async -> AppResult<Organization> {
    await state.record(.getOrganization(id: id), \.getOrganization)(id)
  }
}

// MARK: - WhistleSession

/// A `WhistleSession` that counts the session's opens and ends, in the order they came.
public final class FakeWhistleSession: WhistleSession {
  public enum Event: Hashable, Sendable {
    case opened
    case closed
  }

  private let recorded = OSAllocatedUnfairLock<[Event]>(initialState: [])
  private let probes = OSAllocatedUnfairLock<[Event: @Sendable () -> Void]>(initialState: [:])

  public init() {}

  public var events: [Event] { recorded.withLock { $0 } }

  /// Runs `probe` at the moment the session reports `event`, to note what stood at that point.
  public func probe(at event: Event, _ probe: @escaping @Sendable () -> Void) {
    probes.withLock { $0[event] = probe }
  }

  public func onSessionOpen() {
    recorded.withLock { $0.append(.opened) }
    probes.withLock { $0[.opened] }?()
  }

  public func onSessionClosed() async {
    recorded.withLock { $0.append(.closed) }
    probes.withLock { $0[.closed] }?()
  }
}

// MARK: - WhistleWire

/// A `WhistleWire` that carries the DIDs a test names, records what is sent from them and answers
/// with `answer`.
public final class FakeWhistleWire: WhistleWire {
  public struct Sent: Hashable, Sendable {
    public let whistleDid: String
    public let to: String
    public let envelope: String
    /// Whether the frame was packed for a message (`true`) or a receipt, a ratchet or a control frame.
    public let openNavia: Bool
  }

  public enum Call: Hashable, Sendable {
    case wake(String)
    case holdFor(String)
    case wakeAfter(String)
    case retire(String)
  }

  private struct State {
    var carried: Set<String> = []
    var up: Set<String> = []
    var sent: [Sent] = []
    var calls: [Call] = []
    var answer: AckResult = .acked
    var failure: (any Error)?
    var parkAwaitUp = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// Makes `did` a whistle account of this wire, and its link up or down.
  public func carry(_ did: String, up: Bool = false) {
    state.withLock { state in
      state.carried.insert(did)
      if up { state.up.insert(did) } else { state.up.remove(did) }
    }
  }

  public var answer: AckResult {
    get { state.withLock { $0.answer } }
    set { state.withLock { $0.answer = newValue } }
  }

  /// Makes `awaitUp` wait until its caller is cancelled, for a test of a cancelled close.
  public var parkAwaitUp: Bool {
    get { state.withLock { $0.parkAwaitUp } }
    set { state.withLock { $0.parkAwaitUp = newValue } }
  }

  /// An error every send throws, for a test of a send that fails.
  public var failure: (any Error)? {
    get { state.withLock { $0.failure } }
    set { state.withLock { $0.failure = newValue } }
  }

  public var sent: [Sent] { state.withLock { $0.sent } }
  public var calls: [Call] { state.withLock { $0.calls } }

  /// The DIDs retired, in order.
  public var retired: [String] {
    calls.compactMap { if case .retire(let did) = $0 { did } else { nil } }
  }

  public func carries(_ did: String) async throws -> Bool {
    state.withLock { $0.carried.contains(did) }
  }

  public func isUp(_ whistleDid: String) -> Bool { state.withLock { $0.up.contains(whistleDid) } }

  public func wake(_ whistleDid: String) { state.withLock { $0.calls.append(.wake(whistleDid)) } }

  public func awaitUp(_ whistleDid: String, timeout: Duration) async -> Bool {
    let parked = state.withLock { state in
      state.calls.append(.wake(whistleDid))
      return state.parkAwaitUp
    }
    while parked && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    return state.withLock { $0.up.contains(whistleDid) }
  }

  public func send(whistleDid: String, to: String, envelope: String, openNavia: Bool) async throws
    -> AckResult
  {
    if let failure = state.withLock({ $0.failure }) { throw failure }
    return state.withLock { state in
      if !state.up.contains(whistleDid) {
        // A send into a link that is down wakes it, as the real one does
        state.calls.append(.wake(whistleDid))
        return AckResult.notConnected
      }
      state.sent.append(
        Sent(whistleDid: whistleDid, to: to, envelope: envelope, openNavia: openNavia))
      return state.answer
    }
  }

  public func sendUnconfirmed(whistleDid: String, to: String, envelope: String, openNavia: Bool)
    async throws -> Bool
  {
    if let failure = state.withLock({ $0.failure }) { throw failure }
    return state.withLock { state in
      if !state.up.contains(whistleDid) { return false }
      state.sent.append(
        Sent(whistleDid: whistleDid, to: to, envelope: envelope, openNavia: openNavia))
      return true
    }
  }

  public func holdFor(_ whistleDid: String, duration: Duration) {
    state.withLock { $0.calls.append(.holdFor(whistleDid)) }
  }

  public func wakeAfter(_ whistleDid: String, delay: Duration) {
    state.withLock { $0.calls.append(.wakeAfter(whistleDid)) }
  }

  public func retire(_ whistleDid: String) {
    state.withLock { $0.calls.append(.retire(whistleDid)) }
  }
}

// MARK: - WhistleTransport

/// A `WhistleTransport` with a state a test sets per conversation, and a record of the pins.
public final class FakeWhistleTransport: WhistleTransport {
  public enum Call: Hashable, Sendable {
    case pin(String)
    case unpin(String)
    case warmUp
  }

  private struct State {
    var states: [String: WhistleLinkState] = [:]
    var continuations: [String: [UUID: AsyncStream<WhistleLinkState>.Continuation]] = [:]
    var calls: [Call] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let held = OSAllocatedUnfairLock(initialState: false)

  public init() {}

  public var calls: [Call] { state.withLock { $0.calls } }

  /// Whether a stream of `state(of:)` stays open after the state it starts with, as the real
  /// transport's does. It ends by default, so a screen's job over it ends and a test that waits
  /// for its jobs to finish does not wait for ever; a test of the banner opens it with
  /// `holdStreamsOpen()` and counts that one job as parked.
  public var holdsStreamsOpen: Bool { held.withLock { $0 } }

  public func holdStreamsOpen() { held.withLock { $0 = true } }

  /// Sets the state of `conversationId`'s link, which every stream of it receives.
  public func set(_ link: WhistleLinkState, for conversationId: String) {
    let waiting = state.withLock { state -> [AsyncStream<WhistleLinkState>.Continuation] in
      state.states[conversationId] = link
      return Array((state.continuations[conversationId] ?? [:]).values)
    }
    for continuation in waiting { continuation.yield(link) }
  }

  public func state(of conversationId: String) -> AsyncStream<WhistleLinkState> {
    let (stream, continuation) = AsyncStream.makeStream(of: WhistleLinkState.self)
    let id = UUID()
    let current = state.withLock { state -> WhistleLinkState in
      state.continuations[conversationId, default: [:]][id] = continuation
      return state.states[conversationId] ?? .idle
    }
    continuation.yield(current)
    if !holdsStreamsOpen { continuation.finish() }
    continuation.onTermination = { [weak self] _ in
      self?.state.withLock { _ = $0.continuations[conversationId]?.removeValue(forKey: id) }
    }
    return stream
  }

  public func pin(_ conversationId: String) {
    state.withLock { $0.calls.append(.pin(conversationId)) }
  }

  public func unpin(_ conversationId: String) {
    state.withLock { $0.calls.append(.unpin(conversationId)) }
  }

  public func warmUp() { state.withLock { $0.calls.append(.warmUp) } }
}
