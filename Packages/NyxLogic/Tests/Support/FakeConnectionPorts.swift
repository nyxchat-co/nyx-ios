import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import os

// In-memory fakes of the mediator socket, Navia and the network monitor, as the chat domain
// takes them.

// MARK: - WebSocketRepository

/// An in-memory `WebSocketRepository` whose connection state a test sets through `connected`. Every
/// send is refused with `.notConnected` unless stubbed.
public final class FakeWebSocketRepository: WebSocketRepository {
  public enum Call: Hashable, Sendable {
    case awaitConnected(timeoutMs: Int64)
    case connect
    case disconnect
    case awaitInboundIdle
    case claimUpdateRequiredProbe
    case sendRouted(RoutedFrame)
    case sendRoutedUnconfirmed(RoutedFrame)
    case sendRoutedAndConfirm(RoutedFrame, timeoutMs: Int64)
    case addMessageHandler(id: String)
    case removeMessageHandler(id: String)
    case replayInbox
  }

  public struct Stubs: Sendable {
    public var connect: @Sendable () async throws -> Void = {}
    public var disconnect: @Sendable () async throws -> Void = {}
    public var claimUpdateRequiredProbe: @Sendable () -> Bool = { false }
    /// A send the mediator ACKed, unless stubbed.
    public var sendRouted: @Sendable (RoutedFrame) async throws -> Void = { _ in }
    public var sendRoutedUnconfirmed: @Sendable (RoutedFrame) async throws -> Void = { _ in }
    public var sendRoutedAndConfirm:
      @Sendable (_ frame: RoutedFrame, _ timeoutMs: Int64) async throws -> AckResult = { _, _ in
        .notConnected
      }
    public var awaitInboundIdle: @Sendable () async throws -> Void = {}
    /// What `awaitConnected(timeoutMs:)` answers; unset, it answers `connected` at once.
    public var awaitConnected: (@Sendable (_ timeoutMs: Int64) async throws -> Bool)? = nil

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())
  private let connection = StateValue(true)
  private let dialling = StateValue(false)
  private let updateRequiredValue = StateValue<UpdateRequired?>(nil)
  private let softUpdateValue = StateValue<SoftUpdate?>(nil)
  private let clockFaultValue = StateValue(false)
  private let readersPastFirstValue = OSAllocatedUnfairLock(initialState: 0)
  private let queue = OSAllocatedUnfairLock(initialState: QueueProgress())
  private let handlers = OSAllocatedUnfairLock<
    [String: @Sendable (String) async throws -> Void]
  >(initialState: [:])

  public init(connected: Bool = true) {
    connection.value = connected
  }

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  /// What `isConnected` answers, and what `observeIsConnected()` streams.
  public var connected: Bool {
    get { connection.value }
    set { connection.value = newValue }
  }

  /// How many readers of `observeIsConnected()` have taken the value they started with and come
  /// back for the next one: the collectors `runCurrent()` leaves waiting on a `StateFlow`.
  public var connectionReadersPastFirstValue: Int { readersPastFirstValue.withLock { $0 } }

  /// The handlers registered, by id.
  public var handlerIds: [String] { handlers.withLock { Array($0.keys) } }

  /// The handler registered under `id`, or nil when none is.
  public func handler(id: String) -> (@Sendable (String) async throws -> Void)? {
    handlers.withLock { $0[id] }
  }

  /// Hands `message` to every handler registered, one after the other, as the socket would.
  public func deliver(_ message: String) async throws {
    let registered = handlers.withLock { Array($0.values) }
    for handler in registered { try await handler(message) }
  }

  public var isConnected: Bool { connection.value }

  public var queueProgress: QueueProgress {
    get { queue.withLock { $0 } }
    set { queue.withLock { $0 = newValue } }
  }

  /// What `observeIsDialling()` streams.
  public var isDialling: Bool {
    get { dialling.value }
    set { dialling.value = newValue }
  }

  public func observeIsDialling() -> AsyncStream<Bool> { dialling.observe() }

  public func observeIsConnected() -> AsyncStream<Bool> {
    let reader = ConnectionReader(
      connection.observe(), readersPastFirstValue: readersPastFirstValue)
    return AsyncStream { await reader.next() }
  }

  public func awaitConnected(timeoutMs: Int64) async throws -> Bool {
    guard let stub = state.record(.awaitConnected(timeoutMs: timeoutMs), \.awaitConnected) else {
      return connection.value
    }
    return try await stub(timeoutMs)
  }

  public func connect() async throws {
    try await state.record(.connect, \.connect)()
  }

  public func disconnect() async throws {
    try await state.record(.disconnect, \.disconnect)()
  }

  public func awaitInboundIdle() async throws {
    try await state.record(.awaitInboundIdle, \.awaitInboundIdle)()
  }

  /// What `updateRequired` answers, and what `observeUpdateRequired()` streams.
  public var updateRequired: UpdateRequired? {
    get { updateRequiredValue.value }
    set { updateRequiredValue.value = newValue }
  }

  public func observeUpdateRequired() -> AsyncStream<UpdateRequired?> {
    updateRequiredValue.observe()
  }

  /// What `observeSoftUpdate()` streams.
  public var softUpdate: SoftUpdate? {
    get { softUpdateValue.value }
    set { softUpdateValue.value = newValue }
  }

  public func observeSoftUpdate() -> AsyncStream<SoftUpdate?> { softUpdateValue.observe() }

  /// What `clockFault` answers, and what `observeClockFault()` streams.
  public var clockFault: Bool {
    get { clockFaultValue.value }
    set { clockFaultValue.value = newValue }
  }

  public func observeClockFault() -> AsyncStream<Bool> { clockFaultValue.observe() }

  public func claimUpdateRequiredProbe() -> Bool {
    state.record(.claimUpdateRequiredProbe, \.claimUpdateRequiredProbe)()
  }

  public func sendRouted(_ frame: RoutedFrame) async throws {
    try await state.record(.sendRouted(frame), \.sendRouted)(frame)
  }

  public func sendRoutedUnconfirmed(_ frame: RoutedFrame) async throws {
    try await state.record(.sendRoutedUnconfirmed(frame), \.sendRoutedUnconfirmed)(frame)
  }

  public func sendRoutedAndConfirm(_ frame: RoutedFrame, timeoutMs: Int64) async throws
    -> AckResult
  {
    try await state.record(
      .sendRoutedAndConfirm(frame, timeoutMs: timeoutMs), \.sendRoutedAndConfirm)(
        frame, timeoutMs)
  }

  public func addMessageHandler(
    id: String, handler: @escaping @Sendable (String) async throws -> Void
  ) {
    state.record(.addMessageHandler(id: id)) { _ in () }
    handlers.withLock { $0[id] = handler }
  }

  public func removeMessageHandler(id: String) {
    state.record(.removeMessageHandler(id: id)) { _ in () }
    _ = handlers.withLock { $0.removeValue(forKey: id) }
  }

  public func replayInbox() async {
    state.record(.replayInbox) { _ in () }
  }
}

/// One reader of `FakeWebSocketRepository.observeIsConnected()`: the connection's values, which
/// adds one to `readersPastFirstValue` when its reader asks for the second.
///
/// `@unchecked Sendable`: its one reader asks for one value at a time, as an `AsyncStream`
/// iterator requires, so nothing touches `iterator` or `asks` from two tasks at once.
private final class ConnectionReader: @unchecked Sendable {
  private var iterator: AsyncStream<Bool>.Iterator
  private var asks = 0
  private let readersPastFirstValue: OSAllocatedUnfairLock<Int>

  init(_ values: AsyncStream<Bool>, readersPastFirstValue: OSAllocatedUnfairLock<Int>) {
    iterator = values.makeAsyncIterator()
    self.readersPastFirstValue = readersPastFirstValue
  }

  func next() async -> Bool? {
    asks += 1
    if asks == 2 { readersPastFirstValue.withLock { $0 += 1 } }
    return await iterator.next()
  }
}

// MARK: - NaviaRepository

/// An in-memory `NaviaRepository`: `initialize()` and `close()` succeed unless stubbed, and every
/// `AppResult` member fails with a `generalError` naming it, unless stubbed.
public final class FakeNaviaRepository: NaviaRepository {
  public enum Call: Hashable, Sendable {
    case generateDID(serviceEndpoint: String, routingKeys: [String])
    case generateWhistleDID(serviceEndpoint: String, routingKeys: [String])
    case packRouted(String, senderDID: String, recipientDID: String)
    case storeSecureData(category: String, key: String, value: String)
    case getSecureData(category: String, key: String)
    case updateSecureData(category: String, key: String, value: String)
    case removeSecureData(category: String, key: String)
    case initialize
    case isInitialized
    case close
    case ratchetPeersAdded(ourGroupDid: String, memberDids: [String])
    case ratchetPeersRemoved(ourGroupDid: String, memberDids: [String])
    case mintRatchetBundle(did: String)
    case startRatchetSession(ourDid: String, peerDid: String, bundle: PeerBundle)
    case rebindRatchetPeer(
      ourDid: String, oldPeerDid: String, newPeerDid: String, bundle: PeerBundle)
  }

  /// nyx-android's `TEST_PEER_BUNDLE`: 32 bytes of 1 and 32 bytes of 2, a 1184-byte ML-KEM key of 3s.
  /// Its capability byte is 0xA5 here, where Android's is 0, so a caps that is dropped on the way
  /// shows.
  public static let testBundle = PeerBundle(
    ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
    kem: Data(repeating: 3, count: 1184), caps: 0xA5)

  public struct Stubs: Sendable {
    /// The bundle every `mintRatchetBundle` answers, `testBundle` unless stubbed.
    public var mintRatchetBundle: @Sendable (_ did: String) async -> AppResult<PeerBundle> = { _ in
      .success(FakeNaviaRepository.testBundle)
    }
    /// Succeeds unless stubbed.
    public var startRatchetSession:
      @Sendable (_ ourDid: String, _ peerDid: String, _ bundle: PeerBundle) async ->
        AppResult<Void> = { _, _, _ in .success(()) }
    /// Runs `alongside` and succeeds unless stubbed, an error result when `alongside` throws. A
    /// stub that moves the pair itself passes `alongside` to its transaction.
    public var rebindRatchetPeer:
      @Sendable (
        _ ourDid: String, _ oldPeerDid: String, _ newPeerDid: String, _ bundle: PeerBundle,
        _ alongside: @Sendable () async throws -> Void
      ) async -> AppResult<Void> = { _, _, _, _, alongside in
        do {
          try await alongside()
          return .success(())
        } catch is CancellationError {
          return .error(.generalError(message: "cancelled", cause: CancellationError()))
        } catch {
          return .error(.generalError(message: "alongside failed"))
        }
      }
    public var ratchetPeersAdded:
      @Sendable (_ ourGroupDid: String, _ memberDids: [String]) async -> Void = { _, _ in }
    public var ratchetPeersRemoved:
      @Sendable (_ ourGroupDid: String, _ memberDids: [String]) async -> Void = { _, _ in }
    public var generateDID:
      @Sendable (_ serviceEndpoint: String, _ routingKeys: [String]) async -> AppResult<String> = {
        _, _ in .error(AppError.generalError(message: "generateDID is not stubbed"))
      }
    public var generateWhistleDID:
      @Sendable (_ serviceEndpoint: String, _ routingKeys: [String]) async -> AppResult<String> = {
        _, _ in .error(AppError.generalError(message: "generateWhistleDID is not stubbed"))
      }
    public var initialize: @Sendable () async throws -> Void = {}
    public var isInitialized: @Sendable () async -> Bool = { false }
    public var close: @Sendable () async -> Void = {}
    public var packRouted:
      @Sendable (_ message: String, _ senderDID: String, _ recipientDID: String) async ->
        AppResult<RoutedFrame> = { _, _, _ in
          .error(AppError.generalError(message: "packRouted is not stubbed"))
        }
    public var storeSecureData:
      @Sendable (_ category: String, _ key: String, _ value: String) async -> AppResult<Void> = {
        _, _, _ in .error(AppError.generalError(message: "storeSecureData is not stubbed"))
      }
    public var getSecureData:
      @Sendable (_ category: String, _ key: String) async -> AppResult<String?> = { _, _ in
        .error(AppError.generalError(message: "getSecureData is not stubbed"))
      }
    public var updateSecureData:
      @Sendable (_ category: String, _ key: String, _ value: String) async -> AppResult<Void> = {
        _, _, _ in .error(AppError.generalError(message: "updateSecureData is not stubbed"))
      }
    public var removeSecureData:
      @Sendable (_ category: String, _ key: String) async -> AppResult<Void> = { _, _ in
        .error(AppError.generalError(message: "removeSecureData is not stubbed"))
      }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func generateDID(serviceEndpoint: String, routingKeys: [String]) async
    -> AppResult<String>
  {
    await state.record(
      .generateDID(serviceEndpoint: serviceEndpoint, routingKeys: routingKeys), \.generateDID)(
        serviceEndpoint, routingKeys)
  }

  public func generateWhistleDID(serviceEndpoint: String, routingKeys: [String]) async
    -> AppResult<String>
  {
    await state.record(
      .generateWhistleDID(serviceEndpoint: serviceEndpoint, routingKeys: routingKeys),
      \.generateWhistleDID)(serviceEndpoint, routingKeys)
  }

  public func packRouted(_ message: String, senderDID: String, recipientDID: String) async
    -> AppResult<RoutedFrame>
  {
    await state.record(
      .packRouted(message, senderDID: senderDID, recipientDID: recipientDID), \.packRouted)(
        message, senderDID, recipientDID)
  }

  public func storeSecureData(category: String, key: String, value: String) async
    -> AppResult<Void>
  {
    await state.record(
      .storeSecureData(category: category, key: key, value: value), \.storeSecureData)(
        category, key, value)
  }

  public func getSecureData(category: String, key: String) async -> AppResult<String?> {
    await state.record(.getSecureData(category: category, key: key), \.getSecureData)(
      category, key)
  }

  public func updateSecureData(category: String, key: String, value: String) async
    -> AppResult<Void>
  {
    await state.record(
      .updateSecureData(category: category, key: key, value: value), \.updateSecureData)(
        category, key, value)
  }

  public func removeSecureData(category: String, key: String) async -> AppResult<Void> {
    await state.record(.removeSecureData(category: category, key: key), \.removeSecureData)(
      category, key)
  }

  public func initialize() async throws {
    try await state.record(.initialize, \.initialize)()
  }

  public func isInitialized() async -> Bool {
    await state.record(.isInitialized, \.isInitialized)()
  }

  public func close() async {
    await state.record(.close, \.close)()
  }

  public func ratchetPeersAdded(ourGroupDid: String, memberDids: [String]) async {
    await state.record(
      .ratchetPeersAdded(ourGroupDid: ourGroupDid, memberDids: memberDids), \.ratchetPeersAdded)(
        ourGroupDid, memberDids)
  }

  public func ratchetPeersRemoved(ourGroupDid: String, memberDids: [String]) async {
    await state.record(
      .ratchetPeersRemoved(ourGroupDid: ourGroupDid, memberDids: memberDids),
      \.ratchetPeersRemoved)(ourGroupDid, memberDids)
  }

  public func mintRatchetBundle(did: String) async -> AppResult<PeerBundle> {
    await state.record(.mintRatchetBundle(did: did), \.mintRatchetBundle)(did)
  }

  public func startRatchetSession(ourDid: String, peerDid: String, bundle: PeerBundle) async
    -> AppResult<Void>
  {
    await state.record(
      .startRatchetSession(ourDid: ourDid, peerDid: peerDid, bundle: bundle),
      \.startRatchetSession)(ourDid, peerDid, bundle)
  }

  public func rebindRatchetPeer(
    ourDid: String, oldPeerDid: String, newPeerDid: String, bundle: PeerBundle,
    alongside: @Sendable () async throws -> Void
  ) async -> AppResult<Void> {
    await state.record(
      .rebindRatchetPeer(
        ourDid: ourDid, oldPeerDid: oldPeerDid, newPeerDid: newPeerDid, bundle: bundle),
      \.rebindRatchetPeer)(ourDid, oldPeerDid, newPeerDid, bundle, alongside)
  }
}

// MARK: - NetworkConnectivityRepository

/// An in-memory `NetworkConnectivityRepository` whose state a test sets through `status`.
public final class FakeNetworkConnectivityRepository: NetworkConnectivityRepository {
  private let status = StateValue(NetworkStatus.connected)
  private let connected = StateValue(true)
  private let monitoring = OSAllocatedUnfairLock(initialState: false)

  public init() {}

  /// Sets the status, and whether the device is connected with it: only `.connected` is.
  public func setStatus(_ newStatus: NetworkStatus) {
    status.value = newStatus
    connected.value = newStatus == .connected
  }

  /// Whether `startMonitoring()` ran more recently than `stopMonitoring()`.
  public var isMonitoring: Bool { monitoring.withLock { $0 } }

  public var networkStatus: NetworkStatus { status.value }

  public func observeNetworkStatus() -> AsyncStream<NetworkStatus> { status.observe() }

  public var isConnected: Bool { connected.value }

  public func observeIsConnected() -> AsyncStream<Bool> { connected.observe() }

  public func startMonitoring() async throws { monitoring.withLock { $0 = true } }

  public func stopMonitoring() async throws { monitoring.withLock { $0 = false } }
}
