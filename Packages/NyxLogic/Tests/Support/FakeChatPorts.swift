import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import os

// In-memory fakes of the smaller repositories and ports the chat domain takes. Each records its
// calls in `calls` and answers with its stubs in `Stubs`, which a test replaces through `stub(_:)`.

/// A lock-guarded record of calls and the stubs that answer them, shared by the fakes below.
public final class FakeState<Call: Sendable, Stubs: Sendable>: Sendable {
  private struct State: Sendable {
    var calls: [Call] = []
    var stubs: Stubs
  }

  private let state: OSAllocatedUnfairLock<State>

  init(_ stubs: Stubs) {
    state = OSAllocatedUnfairLock(initialState: State(stubs: stubs))
  }

  var calls: [Call] { state.withLock { $0.calls } }

  func stub(_ update: (inout Stubs) -> Void) {
    state.withLockUnchecked { update(&$0.stubs) }
  }

  func record<Stub>(_ call: Call, _ stub: (Stubs) -> Stub) -> Stub {
    state.withLockUnchecked { state in
      state.calls.append(call)
      return stub(state.stubs)
    }
  }

  func read<Value>(_ value: (Stubs) -> Value) -> Value {
    state.withLockUnchecked { value($0.stubs) }
  }
}

// MARK: - ContactRepository

/// An in-memory `ContactRepository`.
public final class FakeContactRepository: ContactRepository {
  public enum Call: Hashable, Sendable {
    case getAllContactsGrouped
    case searchContacts(query: String)
    case toggleContactSelection(contactId: String)
    case getSelectedContacts
    case clearSelections
    case upsertDirectContact(conversationId: String, peerDid: String, displayName: String)
    case syncContactsFromConversations
    case setNickname(conversationId: String, nickname: String?)
    case setPicture(conversationId: String, jpeg: Data?)
  }

  public struct Stubs: Sendable {
    public var getAllContactsGrouped: @Sendable () async throws -> [ContactGroup] = { [] }
    public var searchContacts: @Sendable (_ query: String) async throws -> [Contact] = { _ in [] }
    public var toggleContactSelection: @Sendable (_ contactId: String) async throws -> Contact = {
      _ in throw TestFailure("toggleContactSelection is not stubbed")
    }
    public var getSelectedContacts: @Sendable () async throws -> [Contact] = { [] }
    public var clearSelections: @Sendable () async throws -> Void = {}
    public var upsertDirectContact:
      @Sendable (_ conversationId: String, _ peerDid: String, _ displayName: String) async throws ->
        Void = { _, _, _ in }
    public var syncContactsFromConversations: @Sendable () async throws -> Void = {}
    public var setNickname:
      @Sendable (_ conversationId: String, _ nickname: String?) async throws ->
        Void = { _, _ in }
    public var setPicture:
      @Sendable (_ conversationId: String, _ jpeg: Data?) async throws ->
        Void = { _, _ in }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func getAllContactsGrouped() async throws -> [ContactGroup] {
    try await state.record(.getAllContactsGrouped, \.getAllContactsGrouped)()
  }

  public func searchContacts(query: String) async throws -> [Contact] {
    try await state.record(.searchContacts(query: query), \.searchContacts)(query)
  }

  public func toggleContactSelection(contactId: String) async throws -> Contact {
    try await state.record(
      .toggleContactSelection(contactId: contactId), \.toggleContactSelection)(contactId)
  }

  public func getSelectedContacts() async throws -> [Contact] {
    try await state.record(.getSelectedContacts, \.getSelectedContacts)()
  }

  public func clearSelections() async throws {
    try await state.record(.clearSelections, \.clearSelections)()
  }

  public func upsertDirectContact(conversationId: String, peerDid: String, displayName: String)
    async throws
  {
    try await state.record(
      .upsertDirectContact(
        conversationId: conversationId, peerDid: peerDid, displayName: displayName),
      \.upsertDirectContact)(conversationId, peerDid, displayName)
  }

  public func syncContactsFromConversations() async throws {
    try await state.record(.syncContactsFromConversations, \.syncContactsFromConversations)()
  }

  public func setNickname(conversationId: String, nickname: String?) async throws {
    try await state.record(
      .setNickname(conversationId: conversationId, nickname: nickname), \.setNickname)(
        conversationId, nickname)
  }

  public func setPicture(conversationId: String, jpeg: Data?) async throws {
    try await state.record(.setPicture(conversationId: conversationId, jpeg: jpeg), \.setPicture)(
      conversationId, jpeg)
  }
}

// MARK: - RecentContactsRepository

/// An in-memory `RecentContactsRepository`.
public final class FakeRecentContactsRepository: RecentContactsRepository {
  public enum Call: Hashable, Sendable {
    case getRecentContacts(limit: Int)
    case recordContactInteraction(userId: String, contactedAt: Int64)
    case searchPeople(query: String, limit: Int)
  }

  public struct Stubs: Sendable {
    public var getRecentContacts:
      @Sendable (_ limit: Int) -> AsyncThrowingStream<[RecentContact], any Error> = { _ in
        TestStreams.of()
      }
    public var recordContactInteraction:
      @Sendable (_ userId: String, _ contactedAt: Int64) async throws -> Void = { _, _ in }
    public var searchPeople:
      @Sendable (_ query: String, _ limit: Int) -> AsyncThrowingStream<[RecentContact], any Error> =
        { _, _ in TestStreams.of() }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func getRecentContacts(limit: Int) -> AsyncThrowingStream<[RecentContact], any Error> {
    state.record(.getRecentContacts(limit: limit), \.getRecentContacts)(limit)
  }

  public func recordContactInteraction(userId: String, contactedAt: Int64) async throws {
    try await state.record(
      .recordContactInteraction(userId: userId, contactedAt: contactedAt),
      \.recordContactInteraction)(userId, contactedAt)
  }

  public func searchPeople(query: String, limit: Int) -> AsyncThrowingStream<
    [RecentContact], any Error
  > {
    state.record(.searchPeople(query: query, limit: limit), \.searchPeople)(query, limit)
  }
}

// MARK: - AttachmentTransferRepository

/// An in-memory `AttachmentTransferRepository`. Every replay is a text's (`.send`) unless stubbed.
public final class FakeAttachmentTransferRepository: AttachmentTransferRepository {
  public enum Call: Hashable, Sendable {
    case enqueueSend(messageId: String)
    case cancel(messageId: String)
    case replayOf(messageId: String)
    case rescheduleAfterPin
    case stopAtLogout
    case onDescriptorStored(messageId: String)
    case download(attachmentId: String)
    case stopDownload(attachmentId: String)
  }

  public struct Stubs: Sendable {
    public var sendFailures: @Sendable () -> AsyncStream<[String: AttachmentSendFailure]> = {
      AsyncStream { $0.finish() }
    }
    public var enqueueSend: @Sendable (_ messageId: String) async throws -> Void = { _ in }
    public var cancel: @Sendable (_ messageId: String) async throws -> Bool = { _ in false }
    public var replayOf: @Sendable (_ messageId: String) async throws -> OutboxReplay = { _ in
      .send
    }
    public var rescheduleAfterPin: @Sendable () async throws -> Void = {}
    public var stopAtLogout: @Sendable () async throws -> Void = {}
    /// Runs at each hand-over, after it is recorded: what a test watches the order of calls by.
    public var onDescriptorStored: @Sendable (_ messageId: String) -> Void = { _ in }
    public var download: @Sendable (_ attachmentId: String) async throws -> Bool = { _ in false }
    public var stopDownload: @Sendable (_ attachmentId: String) async throws -> Bool = { _ in false
    }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public var sendFailures: AsyncStream<[String: AttachmentSendFailure]> {
    state.read(\.sendFailures)()
  }

  public func enqueueSend(messageId: String) async throws {
    try await state.record(.enqueueSend(messageId: messageId), \.enqueueSend)(messageId)
  }

  public func cancel(messageId: String) async throws -> Bool {
    try await state.record(.cancel(messageId: messageId), \.cancel)(messageId)
  }

  public func replayOf(messageId: String) async throws -> OutboxReplay {
    try await state.record(.replayOf(messageId: messageId), \.replayOf)(messageId)
  }

  public func rescheduleAfterPin() async throws {
    try await state.record(.rescheduleAfterPin, \.rescheduleAfterPin)()
  }

  public func stopAtLogout() async throws {
    try await state.record(.stopAtLogout, \.stopAtLogout)()
  }

  public func onDescriptorStored(messageId: String) {
    state.record(.onDescriptorStored(messageId: messageId), \.onDescriptorStored)(messageId)
  }

  public func download(attachmentId: String) async throws -> Bool {
    try await state.record(.download(attachmentId: attachmentId), \.download)(attachmentId)
  }

  public func stopDownload(attachmentId: String) async throws -> Bool {
    try await state.record(.stopDownload(attachmentId: attachmentId), \.stopDownload)(attachmentId)
  }
}

// MARK: - AppVisibility

/// The app's visibility as a test sets it, and its returns to the foreground and departures from
/// it, which `emitStart()` and `emitStop()` send to every stream of `starts` or `stops` being read,
/// as a `MutableSharedFlow<Unit>` with no replay.
public final class FakeAppVisibility: AppVisibility {
  private struct State: Sendable {
    var visible = true
    var nextReader = 0
    var starts: [Int: AsyncStream<Void>.Continuation] = [:]
    var stops: [Int: AsyncStream<Void>.Continuation] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init(visible: Bool = true) {
    state.withLock { $0.visible = visible }
  }

  /// What `isVisible()` answers.
  public var visible: Bool {
    get { state.withLock { $0.visible } }
    set { state.withLock { $0.visible = newValue } }
  }

  /// How many streams of `starts` are being read.
  public var readerCount: Int { state.withLock { $0.starts.count } }

  /// How many streams of `stops` are being read.
  public var stopReaderCount: Int { state.withLock { $0.stops.count } }

  public func isVisible() -> Bool { visible }

  public var starts: AsyncStream<Void> { reader(\.starts) }

  public var stops: AsyncStream<Void> { reader(\.stops) }

  private func reader(
    _ readers: WritableKeyPath<State, [Int: AsyncStream<Void>.Continuation]> & Sendable
  ) -> AsyncStream<Void> {
    let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
    let id = state.withLock { state in
      defer { state.nextReader += 1 }
      state[keyPath: readers][state.nextReader] = continuation
      return state.nextReader
    }
    continuation.onTermination = { [weak self] _ in
      _ = self?.state.withLock { $0[keyPath: readers].removeValue(forKey: id) }
    }
    return stream
  }

  /// One return to the foreground, for every stream of `starts` being read.
  public func emitStart() {
    let readers = state.withLock { Array($0.starts.values) }
    for reader in readers { reader.yield() }
  }

  /// One departure from the foreground, for every stream of `stops` being read.
  public func emitStop() {
    let readers = state.withLock { Array($0.stops.values) }
    for reader in readers { reader.yield() }
  }
}

// MARK: - DeliveredReceiptQueue

/// A `DeliveredReceiptQueue` that records what it was told and sends nothing.
public final class RecordingDeliveredReceiptQueue: DeliveredReceiptQueue {
  /// One call of `enqueue(conversationId:senderDid:id:)`.
  public struct Receipt: Equatable, Sendable {
    public let conversationId: String
    public let senderDid: String
    public let id: String

    public init(conversationId: String, senderDid: String, id: String) {
      self.conversationId = conversationId
      self.senderDid = senderDid
      self.id = id
    }
  }

  private struct State {
    var receipts: [Receipt] = []
    var flushes = 0
    var onEnqueue: (@Sendable (Receipt) -> Void)?
    var onFlush: (@Sendable () async throws -> Void)?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// Every receipt owed so far, in order.
  public var receipts: [Receipt] { state.withLock { $0.receipts } }

  /// How many times `flushNow()` was called.
  public var flushCount: Int { state.withLock { $0.flushes } }

  /// Runs `hook` on each `enqueue`, after it is recorded.
  public func onEnqueue(_ hook: @escaping @Sendable (Receipt) -> Void) {
    state.withLock { $0.onEnqueue = hook }
  }

  /// Runs `hook` on each `flushNow()`, after it is counted; a hook that throws cancels the flush.
  public func onFlush(_ hook: @escaping @Sendable () async throws -> Void) {
    state.withLock { $0.onFlush = hook }
  }

  public func enqueue(conversationId: String, senderDid: String, id: String) {
    let receipt = Receipt(conversationId: conversationId, senderDid: senderDid, id: id)
    let hook = state.withLock { state in
      state.receipts.append(receipt)
      return state.onEnqueue
    }
    hook?(receipt)
  }

  public func flushNow() async throws(CancellationError) {
    let hook = state.withLock { state in
      state.flushes += 1
      return state.onFlush
    }
    do { try await hook?() } catch { throw CancellationError() }
  }
}

// MARK: - IncomingNotifier

/// An `IncomingNotifier` that records what it was told.
public final class RecordingIncomingNotifier: IncomingNotifier {
  private let notified = OSAllocatedUnfairLock<[NotificationKind]>(initialState: [])

  public init() {}

  /// Every kind notified so far, in order.
  public var kinds: [NotificationKind] { notified.withLock { $0 } }

  public func notifyIncoming(_ kind: NotificationKind) {
    notified.withLock { $0.append(kind) }
  }
}

// MARK: - StateValue

/// A value with observers, as a `MutableStateFlow`: the current value first, then each change.
public final class StateValue<Value: Sendable & Equatable>: Sendable {
  private struct State: Sendable {
    var value: Value
    var nextObserver = 0
    var observers: [Int: AsyncStream<Value>.Continuation] = [:]
  }

  private let state: OSAllocatedUnfairLock<State>

  public init(_ value: Value) {
    state = OSAllocatedUnfairLock(initialState: State(value: value))
  }

  /// The current value; setting a different one notifies every observer.
  public var value: Value {
    get { state.withLock { $0.value } }
    set {
      state.withLock { state in
        guard state.value != newValue else { return }
        state.value = newValue
        for observer in state.observers.values { observer.yield(newValue) }
      }
    }
  }

  /// The current value first, then each change, until the reader is cancelled.
  public func observe() -> AsyncStream<Value> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Value.self, bufferingPolicy: .bufferingNewest(1))
    let id = state.withLock { state in
      defer { state.nextObserver += 1 }
      state.observers[state.nextObserver] = continuation
      continuation.yield(state.value)
      return state.nextObserver
    }
    continuation.onTermination = { [weak self] _ in
      _ = self?.state.withLock { $0.observers.removeValue(forKey: id) }
    }
    return stream
  }
}
