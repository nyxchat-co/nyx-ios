import Foundation
import NyxDomain
import NyxProtocol
import os

/// An in-memory `ControlOutboxRepository`: every call is recorded in `calls`, and each answers with
/// its stub in `Stubs`, which a test replaces through `stub(_:)`.
public final class FakeControlOutboxRepository: ControlOutboxRepository {
  /// One call, with its arguments.
  public enum Call: Sendable, Hashable {
    case setChatTimer(conversationId: String, secs: Int)
    case owePeerTimer(ourDid: String, peerDid: String)
    case setDisplayName(String)
    case renameGroup(groupId: String, name: String)
    case owePeerProfile(conversationId: String, handshake: Bool)
    case owePeerProfileIn(ourDid: String, peerDid: String)
    case oweGroupInfo(groupId: String, memberDids: [String])
    case setAvatar(Data?)
    case setShareAvatar(conversationId: String, share: Bool)
    case setGroupAvatar(groupId: String, jpeg: Data?)
    case react(messageId: String, emoji: String)
    case setPin(messageId: String, until: Int64?)
    case editMessage(messageId: String, text: String)
    case flush
    case flushActedIn(String)
  }

  /// What each member answers.
  public struct Stubs: Sendable {
    public var setChatTimer:
      @Sendable (_ conversationId: String, _ secs: Int) async throws
        -> TimerChange = { _, _ in .changed }
    public var owePeerTimer: @Sendable (_ ourDid: String, _ peerDid: String) async throws -> Void =
      {
        _, _ in
      }
    public var setDisplayName: @Sendable (_ name: String) async throws -> Bool = { _ in true }
    public var owePeerProfile: @Sendable (_ conversationId: String) async throws -> Void = { _ in }
    public var renameGroup: @Sendable (_ groupId: String, _ name: String) async throws -> Bool = {
      _, _ in true
    }
    public var react:
      @Sendable (_ messageId: String, _ emoji: String) async throws -> ReactionOutcome =
        { _, _ in .set }
    public var setPin: @Sendable (_ messageId: String, _ until: Int64?) async throws -> PinOutcome =
      { _, until in until == nil ? .unpinned : .pinned }
    public var editMessage:
      @Sendable (_ messageId: String, _ text: String) async throws -> EditOutcome = { _, _ in
        .edited
      }
    public var flush: @Sendable () async throws -> ControlFlushSummary = {
      ControlFlushSummary(sent: 0, dropped: 0, owed: 0)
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

  /// How many passes were asked for, with a cause or without one.
  public var flushCount: Int {
    calls.filter { call in
      if case .flushActedIn = call { true } else { call == .flush }
    }.count
  }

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

  public func setChatTimer(conversationId: String, secs: Int) async throws -> TimerChange {
    try await record(.setChatTimer(conversationId: conversationId, secs: secs), \.setChatTimer)(
      conversationId, secs)
  }

  public func owePeerTimer(ourDid: String, peerDid: String) async throws {
    try await record(.owePeerTimer(ourDid: ourDid, peerDid: peerDid), \.owePeerTimer)(
      ourDid, peerDid)
  }

  public func setDisplayName(_ name: String) async throws -> Bool {
    try await record(.setDisplayName(name), \.setDisplayName)(name)
  }

  public func renameGroup(groupId: String, name: String) async throws -> Bool {
    try await record(.renameGroup(groupId: groupId, name: name), \.renameGroup)(groupId, name)
  }

  public func owePeerProfile(conversationId: String, handshake: Bool) async throws {
    try await record(
      .owePeerProfile(conversationId: conversationId, handshake: handshake), \.owePeerProfile)(
        conversationId)
  }

  public func owePeerProfile(ourDid: String, peerDid: String) async throws {
    _ = record(.owePeerProfileIn(ourDid: ourDid, peerDid: peerDid)) { _ in () }
  }

  public func oweGroupInfo(groupId: String, memberDids: [String]) async throws {
    _ = record(.oweGroupInfo(groupId: groupId, memberDids: memberDids)) { _ in () }
  }

  public func setAvatar(_ jpeg: Data?) async throws -> Bool {
    record(.setAvatar(jpeg)) { _ in true }
  }

  public func setShareAvatar(conversationId: String, share: Bool) async throws -> Bool {
    record(.setShareAvatar(conversationId: conversationId, share: share)) { _ in true }
  }

  public func setGroupAvatar(groupId: String, jpeg: Data?) async throws -> Bool {
    record(.setGroupAvatar(groupId: groupId, jpeg: jpeg)) { _ in true }
  }

  public func react(messageId: String, emoji: String) async throws -> ReactionOutcome {
    try await record(.react(messageId: messageId, emoji: emoji), \.react)(messageId, emoji)
  }

  public func setPin(messageId: String, until: Int64?) async throws -> PinOutcome {
    try await record(.setPin(messageId: messageId, until: until), \.setPin)(messageId, until)
  }

  public func editMessage(
    messageId: String, text: String, linkPreview: LinkPreview?, mentions: [Mention]
  ) async throws -> EditOutcome {
    try await record(.editMessage(messageId: messageId, text: text), \.editMessage)(
      messageId, text)
  }

  public func flush() async throws -> ControlFlushSummary {
    try await record(.flush, \.flush)()
  }

  public func flush(actedIn key: String) async throws -> ControlFlushSummary {
    try await record(.flushActedIn(key), \.flush)()
  }

  public func flush(from ourDid: String, authenticatedAt: Int64) async throws
    -> ControlFlushSummary
  {
    try await record(.flush, \.flush)()
  }
}

/// An in-memory `MessageControlRepository`, recorded and stubbed as `FakeControlOutboxRepository`.
public final class FakeMessageControlRepository: MessageControlRepository {
  /// One call, with its arguments.
  public enum Call: Sendable, Equatable {
    case applyChatTimer(conversationId: String, byDid: String, timer: ChatTimer, receivedAt: Int64)
    case applyReaction(
      conversationId: String, reactorDid: String, body: ReactionBody, payload: String)
    case applyPin(conversationId: String, actorDid: String, body: PinBody, payload: String)
    case applyEdit(
      conversationId: String, authorDid: String, body: MessageEditBody, payload: String)
    case applyPeerName(
      conversationId: String, peerDid: String, name: ProfileName, receivedAt: Int64)
    case applyMemberName(groupId: String, memberDid: String, name: ProfileName)
    case applyGroupName(groupId: String, byDid: String, name: ProfileName, receivedAt: Int64)
    case applyPeerAvatar(conversationId: String, peerDid: String, avatar: ProfileAvatar)
    case applyGroupAvatar(
      groupId: String, byDid: String, avatar: ProfileAvatar, receivedAt: Int64)
    case applyParked
    case pruneExpired
  }

  /// What each member answers.
  public struct Stubs: Sendable {
    public var applyName: @Sendable () async throws -> Bool = { true }
    public var applyChatTimer:
      @Sendable (_ conversationId: String, _ byDid: String, _ timer: ChatTimer, _ receivedAt: Int64)
        async throws -> Bool = { _, _, _, _ in true }
    public var applyFrame: @Sendable () async throws -> ControlOutcome = { .applied }
    public var hasGroupCreator: @Sendable () async throws -> Bool = { true }
    public var pruneExpired: @Sendable () async throws -> Int = { 0 }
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

  public func applyParked() async throws {
    state.withLock { $0.calls.append(.applyParked) }
  }

  public func hasGroupCreator(groupId: String) async throws -> Bool {
    try await state.withLock { $0.stubs }.hasGroupCreator()
  }

  public func applyReaction(
    conversationId: String, reactorDid: String, body: ReactionBody, payload: String
  ) async throws -> ControlOutcome {
    try await record(
      .applyReaction(
        conversationId: conversationId, reactorDid: reactorDid, body: body, payload: payload),
      \.applyFrame)()
  }

  public func applyPin(
    conversationId: String, actorDid: String, body: PinBody, payload: String
  ) async throws -> ControlOutcome {
    try await record(
      .applyPin(
        conversationId: conversationId, actorDid: actorDid, body: body, payload: payload),
      \.applyFrame)()
  }

  public func applyEdit(
    conversationId: String, authorDid: String, body: MessageEditBody, payload: String
  ) async throws -> ControlOutcome {
    try await record(
      .applyEdit(
        conversationId: conversationId, authorDid: authorDid, body: body, payload: payload),
      \.applyFrame)()
  }

  public func applyChatTimer(
    conversationId: String, byDid: String, timer: ChatTimer, receivedAt: Int64
  ) async throws -> Bool {
    try await record(
      .applyChatTimer(
        conversationId: conversationId, byDid: byDid, timer: timer, receivedAt: receivedAt),
      \.applyChatTimer)(conversationId, byDid, timer, receivedAt)
  }

  public func applyPeerName(
    conversationId: String, peerDid: String, name: ProfileName, receivedAt: Int64
  ) async throws -> Bool {
    try await record(
      .applyPeerName(
        conversationId: conversationId, peerDid: peerDid, name: name, receivedAt: receivedAt),
      \.applyName)()
  }

  public func applyMemberName(groupId: String, memberDid: String, name: ProfileName) async throws
    -> Bool
  {
    try await record(
      .applyMemberName(groupId: groupId, memberDid: memberDid, name: name), \.applyName)()
  }

  public func applyGroupName(
    groupId: String, byDid: String, name: ProfileName, receivedAt: Int64
  ) async throws -> Bool {
    try await record(
      .applyGroupName(groupId: groupId, byDid: byDid, name: name, receivedAt: receivedAt),
      \.applyName)()
  }

  public func applyPeerAvatar(conversationId: String, peerDid: String, avatar: ProfileAvatar)
    async throws -> Bool
  {
    try await record(
      .applyPeerAvatar(conversationId: conversationId, peerDid: peerDid, avatar: avatar),
      \.applyName)()
  }

  public func applyGroupAvatar(
    groupId: String, byDid: String, avatar: ProfileAvatar, receivedAt: Int64
  ) async throws -> Bool {
    try await record(
      .applyGroupAvatar(
        groupId: groupId, byDid: byDid, avatar: avatar, receivedAt: receivedAt),
      \.applyName)()
  }

  public func pruneExpired() async throws -> Int {
    try await record(.pruneExpired, \.pruneExpired)()
  }
}

/// An in-memory `MessageLifetimeRepository`, recorded and stubbed as
/// `FakeControlOutboxRepository`. The two observed streams are the ones a test feeds through
/// `nextExpiry` and `viewOnceBacklog`.
public final class FakeMessageLifetimeRepository: MessageLifetimeRepository {
  /// One call, with its arguments.
  public enum Call: Sendable, Hashable {
    case startMissingClocks
    case expireDue
    case consumeViewOnceBacklog
    case openViewOnce(messageId: String)
    case consumeViewOnce(messageId: String)
  }

  /// What each member answers.
  public struct Stubs: Sendable {
    public var startMissingClocks: @Sendable () async throws -> Void = {}
    public var expireDue: @Sendable () async throws -> ExpiryResult = {
      ExpiryResult(expired: 0, heldBack: 0)
    }
    public var consumeViewOnceBacklog: @Sendable () async throws -> Int = { 0 }
    public var openViewOnce: @Sendable (_ messageId: String) async throws -> ViewOnceOpen = { _ in
      .opened
    }
    public var consumeViewOnce: @Sendable (_ messageId: String) async throws -> Void = { _ in }
  }

  private struct State: Sendable {
    var calls: [Call] = []
    var stubs = Stubs()
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The earliest due time the repository reports; set it to move the next sweep.
  public let nextExpiry: FakeValueStream<Int64?>

  /// The count of view-once items with no use left.
  public let viewOnceBacklog: FakeValueStream<Int>

  public init() {
    nextExpiry = FakeValueStream(nil)
    viewOnceBacklog = FakeValueStream(0)
  }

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

  public func startMissingClocks() async throws {
    try await record(.startMissingClocks, \.startMissingClocks)()
  }

  public func observeNextExpiry() -> AsyncThrowingStream<Int64?, any Error> {
    nextExpiry.stream()
  }

  public func observeViewOnceBacklog() -> AsyncThrowingStream<Int, any Error> {
    viewOnceBacklog.stream()
  }

  public func consumeViewOnceBacklog() async throws -> Int {
    try await record(.consumeViewOnceBacklog, \.consumeViewOnceBacklog)()
  }

  public func expireDue() async throws -> ExpiryResult {
    try await record(.expireDue, \.expireDue)()
  }

  public func openViewOnce(messageId: String) async throws -> ViewOnceOpen {
    try await record(.openViewOnce(messageId: messageId), \.openViewOnce)(messageId)
  }

  public func consumeViewOnce(messageId: String) async throws {
    try await record(.consumeViewOnce(messageId: messageId), \.consumeViewOnce)(messageId)
  }
}

/// A value a test sets, which each stream it handed out yields at once and again on every change:
/// the shape of a database observation.
public final class FakeValueStream<Value: Sendable>: Sendable {
  private struct State: Sendable {
    var value: Value
    var continuations: [UUID: AsyncThrowingStream<Value, any Error>.Continuation] = [:]
  }

  private let state: OSAllocatedUnfairLock<State>

  public init(_ value: Value) {
    state = OSAllocatedUnfairLock(initialState: State(value: value))
  }

  /// The value now.
  public var value: Value { state.withLock { $0.value } }

  /// Sets the value and yields it to every open stream.
  public func set(_ value: Value) {
    let open = state.withLock { state -> [AsyncThrowingStream<Value, any Error>.Continuation] in
      state.value = value
      return Array(state.continuations.values)
    }
    for continuation in open { continuation.yield(value) }
  }

  /// A stream that yields the value now and each one set after.
  public func stream() -> AsyncThrowingStream<Value, any Error> {
    AsyncThrowingStream { continuation in
      let id = UUID()
      let current = state.withLock { state -> Value in
        state.continuations[id] = continuation
        return state.value
      }
      continuation.yield(current)
      continuation.onTermination = { [state] _ in
        state.withLock { _ = $0.continuations.removeValue(forKey: id) }
      }
    }
  }
}
