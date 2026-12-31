import Foundation
import NyxDomain
import NyxFoundation
import os

// In-memory fakes of the device-to-device transfer ports. Each session starts in `idle`, as the
// real ones do, and moves through the states the real ones move through when the test drives it:
// the calls a session answers only in one state (`confirmSas` while `paired`) are ignored in any
// other, as the real server ignores them. Every call is recorded in `calls`.

// MARK: - Byte streams

/// An `ArchiveByteSink` that keeps what is written to it.
public final class FakeArchiveSink: ArchiveByteSink {
  private let lock = OSAllocatedUnfairLock(initialState: (written: Data(), closes: 0))

  public init() {}

  /// Everything written so far.
  public var written: Data { lock.withLock { $0.written } }

  /// How many times the stream was closed.
  public var closeCount: Int { lock.withLock { $0.closes } }

  public func write(_ bytes: UnsafeRawBufferPointer) throws {
    let data = Data(bytes)
    lock.withLock { $0.written.append(data) }
  }

  public func close() throws {
    lock.withLock { $0.closes += 1 }
  }
}

/// An `ArchiveByteSource` over `data`: it hands out `chunk` bytes at most per read, and 0 at the
/// end.
public final class FakeArchiveSource: ArchiveByteSource {
  private let lock: OSAllocatedUnfairLock<Data>
  private let chunk: Int

  public init(_ data: Data, chunk: Int = .max) {
    lock = OSAllocatedUnfairLock(initialState: data)
    self.chunk = chunk
  }

  private let cancels = OSAllocatedUnfairLock(initialState: 0)

  /// How many times the source was cancelled: an owner that drops it unread cancels it.
  public var cancelCount: Int { cancels.withLock { $0 } }

  public func cancel() { cancels.withLock { $0 += 1 } }

  public func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
    lock.withLockUnchecked { data in
      let count = min(buffer.count, chunk, data.count)
      data.prefix(count).copyBytes(to: buffer)
      data.removeFirst(count)
      return count
    }
  }
}

// MARK: - FakeTransferSender

/// A `TransferSender` that answers from its fields.
///
/// `open()` fails with `openFailure` (in `failed`) or moves to `listening` and returns `qr`.
/// `pair()` is the new phone's arrival. `confirmSas(_:)` takes `sas` while `paired`, three wrong
/// entries end the session in `failed(.sasRejected)`, and the right one moves it to `confirmed` and
/// `streaming`. `awaitChannel()` waits for that, returns `link`, and throws the failure of a failed
/// session, also when its task is cancelled after the session ended (`cancel()` first), as the real
/// channel does; `CancellationError` when the task is cancelled while the session lives.
/// `awaitImported(timeout:)` waits for `completeImported(_:)` unless `setImported(_:)` answered it
/// before.
public final class FakeTransferSender: TransferSender {
  public enum Call: Equatable, Sendable {
    case open
    case confirmSas(String)
    case rejectSas
    case awaitChannel
    case awaitImported(Duration)
    case cancel
  }

  private struct Fields {
    var calls: [Call] = []
    var wrongEntries = 0
    var openFailure: DeviceTransferFailure?
    var link: TransferLink<any ArchiveByteSink>?
    var sas = "123456"
  }

  private let cell = StateCell(DeviceTransferState.idle)
  private let importedCell = StateCell<Bool?>(nil)
  private let fields = OSAllocatedUnfairLock(initialState: Fields())

  /// The QR text `open()` returns.
  public let qr: String

  public init(qr: String = "fake-transfer-qr") {
    self.qr = qr
  }

  public var calls: [Call] { fields.withLock { $0.calls } }

  /// Makes `open()` fail with `failure`.
  public func failOpen(with failure: DeviceTransferFailure) {
    fields.withLock { $0.openFailure = failure }
  }

  /// What `awaitImported(timeout:)` answers, at once, also to a call that is waiting.
  public func setImported(_ imported: Bool) {
    importedCell.value = imported
  }

  /// The new phone's acknowledgement arrives, or not: ends a waiting `awaitImported(timeout:)`.
  public func completeImported(_ imported: Bool) {
    importedCell.value = imported
  }

  /// The session key of the pairing, which a wipe zeroes, once `setPairing(...)` made it.
  public var key: SecretBytes? { fields.withLockUnchecked { $0.link?.key } }

  /// The six digits of the pairing, and the stream `awaitChannel()` hands over.
  public func setPairing(
    sas: String = "123456", sink: any ArchiveByteSink = FakeArchiveSink(),
    key: [UInt8] = [UInt8](repeating: 7, count: 32)
  ) {
    fields.withLock { fields in
      fields.sas = sas
      fields.link = TransferLink(key: SecretBytes(copying: key), stream: sink)
    }
  }

  /// The new phone arrived: `listening` moves to `paired`.
  public func pair() {
    let sas = fields.withLock { $0.sas }
    if case .listening = cell.value { cell.value = .paired(sas: sas) }
  }

  /// Sets the state, whatever it is: for a test that needs a state `pair()` does not reach.
  public func emit(_ state: DeviceTransferState) { cell.value = state }

  /// The session fails for `failure`, as the real one does when the peer leaves or a deadline ends.
  public func fail(with failure: DeviceTransferFailure) { cell.value = .failed(failure) }

  public var state: DeviceTransferState { cell.value }

  public func observeState() -> AsyncStream<DeviceTransferState> { cell.observe() }

  public func open() async throws -> String {
    let failure = fields.withLock { fields -> DeviceTransferFailure? in
      fields.calls.append(.open)
      return fields.openFailure
    }
    if let failure {
      cell.value = .failed(failure)
      throw DeviceTransferException(failure)
    }
    cell.value = .listening(qr: qr)
    return qr
  }

  public func confirmSas(_ typedDigits: String) -> Bool {
    let sas = fields.withLock { fields -> String in
      fields.calls.append(.confirmSas(typedDigits))
      return fields.sas
    }
    guard case .paired = cell.value else { return false }
    if typedDigits == sas {
      cell.value = .confirmed
      cell.value = .streaming(bytes: 0)
      return true
    }
    let wrong = fields.withLock { fields -> Int in
      fields.wrongEntries += 1
      return fields.wrongEntries
    }
    if wrong >= 3 { cell.value = .failed(.sasRejected) }
    return false
  }

  public func rejectSas() {
    fields.withLock { $0.calls.append(.rejectSas) }
    if case .paired = cell.value { cell.value = .failed(.sasRejected) }
  }

  public func awaitChannel() async throws -> TransferLink<any ArchiveByteSink> {
    fields.withLock { $0.calls.append(.awaitChannel) }
    do {
      try await Self.waitForConfirmation(cell)
    } catch is CancellationError {
      // The real session completes its channel with the failure when it ends, so a waiter that is
      // cancelled right after `cancel()` still gets `DeviceTransferException(.cancelled)`.
      if case .failed(let failure) = cell.value { throw DeviceTransferException(failure) }
      throw CancellationError()
    }
    guard let link = fields.withLock({ $0.link }) else {
      throw DeviceTransferException(.protocolViolation)
    }
    return link
  }

  public func awaitImported(timeout: Duration) async -> Bool {
    fields.withLock { $0.calls.append(.awaitImported(timeout)) }
    for await answer in importedCell.observe() {
      if let answer { return answer }
    }
    return false
  }

  public func cancel() {
    fields.withLock { $0.calls.append(.cancel) }
    if !cell.value.isTerminal { cell.value = .failed(.cancelled) }
  }

  /// Returns once the session is confirmed, throws the failure of one that failed.
  static func waitForConfirmation(_ cell: StateCell<DeviceTransferState>) async throws {
    for await state in cell.observe() {
      switch state {
      case .confirmed, .streaming, .done: return
      case .failed(let failure): throw DeviceTransferException(failure)
      default: continue
      }
    }
    throw CancellationError()
  }
}

// MARK: - FakeTransferReceiver

/// A `TransferReceiver` that answers from its fields.
///
/// `connect(qr:)` fails with `connectFailure` (in `failed`) or moves through `connecting` to
/// `paired(sas)`. `confirm()` is the old phone's confirmation. `awaitChannel()` waits for it,
/// returns `link`, and throws the failure of a failed session, or `CancellationError` when its task
/// is cancelled. `sendImported()` is refused after a failure, and fails with `sendImportedFailure`
/// when one is set. Each call is recorded in `calls` and, as its name, in `timeline` when there is
/// one.
public final class FakeTransferReceiver: TransferReceiver {
  public enum Call: Equatable, Sendable {
    case connect(String)
    case awaitChannel
    case sendImported
    case cancel
  }

  private struct Fields {
    var calls: [Call] = []
    var connectFailure: DeviceTransferFailure?
    var link: TransferLink<any ArchiveByteSource>?
    var sas = "123456"
    var sendImportedFailure: DeviceTransferFailure?
  }

  private let cell = StateCell(DeviceTransferState.idle)
  private let fields = OSAllocatedUnfairLock(initialState: Fields())
  private let timeline: Timeline?

  public init(timeline: Timeline? = nil) {
    self.timeline = timeline
  }

  /// The session key of the pairing, which a wipe zeroes, once `setPairing(...)` made it.
  public var key: SecretBytes? { fields.withLockUnchecked { $0.link?.key } }

  /// Makes `sendImported()` fail with `failure`, or work again when it is nil.
  public func failSendImported(with failure: DeviceTransferFailure?) {
    fields.withLock { $0.sendImportedFailure = failure }
  }

  /// The session fails for `failure`, as the real one does when the peer leaves.
  public func fail(with failure: DeviceTransferFailure) { cell.value = .failed(failure) }

  public var calls: [Call] { fields.withLock { $0.calls } }

  /// Makes `connect(qr:)` fail with `failure`.
  public func failConnect(with failure: DeviceTransferFailure) {
    fields.withLock { $0.connectFailure = failure }
  }

  /// The six digits of the pairing, and the stream `awaitChannel()` hands over.
  public func setPairing(
    sas: String = "123456", source: any ArchiveByteSource = FakeArchiveSource(Data()),
    key: [UInt8] = [UInt8](repeating: 7, count: 32)
  ) {
    fields.withLock { fields in
      fields.sas = sas
      fields.link = TransferLink(key: SecretBytes(copying: key), stream: source)
    }
  }

  /// The old phone's user confirmed the SAS: `paired` moves to `confirmed`.
  public func confirm() {
    if case .paired = cell.value {
      cell.value = .confirmed
      cell.value = .streaming(bytes: 0)
    }
  }

  /// Sets the state, whatever it is: for a test that needs a state `confirm()` does not reach.
  public func emit(_ state: DeviceTransferState) { cell.value = state }

  public var state: DeviceTransferState { cell.value }

  public func observeState() -> AsyncStream<DeviceTransferState> { cell.observe() }

  public func connect(qr: String) async throws {
    let (failure, sas) = fields.withLock { fields -> (DeviceTransferFailure?, String) in
      fields.calls.append(.connect(qr))
      return (fields.connectFailure, fields.sas)
    }
    cell.value = .connecting
    if let failure {
      cell.value = .failed(failure)
      throw DeviceTransferException(failure)
    }
    cell.value = .paired(sas: sas)
  }

  public func awaitChannel() async throws -> TransferLink<any ArchiveByteSource> {
    fields.withLock { $0.calls.append(.awaitChannel) }
    try await FakeTransferSender.waitForConfirmation(cell)
    guard let link = fields.withLock({ $0.link }) else {
      throw DeviceTransferException(.protocolViolation)
    }
    return link
  }

  public func sendImported() async throws {
    let failure = fields.withLock { fields -> DeviceTransferFailure? in
      fields.calls.append(.sendImported)
      return fields.sendImportedFailure
    }
    timeline?.record("acknowledged")
    if let failure { throw DeviceTransferException(failure) }
    if case .failed = cell.value { throw DeviceTransferException(.protocolViolation) }
  }

  public func cancel() {
    fields.withLock { $0.calls.append(.cancel) }
    if !cell.value.isTerminal { cell.value = .failed(.cancelled) }
  }
}

// MARK: - FakeTransferSessions

/// A `TransferSessions` that hands out the senders and receivers a test queued, or new ones.
public final class FakeTransferSessions: TransferSessions {
  private struct Fields {
    var senders: [FakeTransferSender] = []
    var receivers: [FakeTransferReceiver] = []
    var madeSenders: [FakeTransferSender] = []
    var madeReceivers: [FakeTransferReceiver] = []
    var skipSasCalls: [Bool] = []
    var onNetwork = true
  }

  private let fields = OSAllocatedUnfairLock(initialState: Fields())

  public init() {}

  /// What `hasLocalNetwork()` answers from here on.
  public func setOnNetwork(_ onNetwork: Bool) {
    fields.withLock { $0.onNetwork = onNetwork }
  }

  public func hasLocalNetwork() async -> Bool {
    fields.withLock { $0.onNetwork }
  }

  /// Queues `sender` for the next `newSender()`.
  public func enqueue(_ sender: FakeTransferSender) {
    fields.withLock { $0.senders.append(sender) }
  }

  /// Queues `receiver` for the next `newReceiver()`.
  public func enqueue(_ receiver: FakeTransferReceiver) {
    fields.withLock { $0.receivers.append(receiver) }
  }

  /// Every sender `newSender()` handed out, in order.
  public var senders: [FakeTransferSender] { fields.withLock { $0.madeSenders } }

  /// The `skipSas` of each `newSender` and `newReceiver` call, in order.
  public var skipSasCalls: [Bool] { fields.withLock { $0.skipSasCalls } }

  /// Every receiver `newReceiver()` handed out, in order.
  public var receivers: [FakeTransferReceiver] { fields.withLock { $0.madeReceivers } }

  public func newSender(skipSas: Bool) -> any TransferSender {
    fields.withLock { fields in
      fields.skipSasCalls.append(skipSas)
      let sender = fields.senders.isEmpty ? FakeTransferSender() : fields.senders.removeFirst()
      fields.madeSenders.append(sender)
      return sender
    }
  }

  public func newReceiver(skipSas: Bool) -> any TransferReceiver {
    fields.withLock { fields in
      fields.skipSasCalls.append(skipSas)
      let receiver =
        fields.receivers.isEmpty ? FakeTransferReceiver() : fields.receivers.removeFirst()
      fields.madeReceivers.append(receiver)
      return receiver
    }
  }
}

// MARK: - FakeSocketHold

/// A `SocketHold` that records what it was asked.
public final class FakeSocketHold: SocketHold {
  public enum Call: Equatable, Sendable {
    case holdDown
    case release(reconnect: Bool)
  }

  private let recorded = OSAllocatedUnfairLock(initialState: [Call]())

  public init() {}

  public var calls: [Call] { recorded.withLock { $0 } }

  /// Whether the socket is held down: the last call was `holdDown()`.
  public var isDown: Bool { recorded.withLock { $0.last == .holdDown } }

  private let gate = OSAllocatedUnfairLock<TestGate?>(initialState: nil)
  private let enteredCount = OSAllocatedUnfairLock(initialState: 0)

  /// Makes every later `holdDown()` wait for `gate` before the hold takes effect, as a hold that
  /// is set on another executor, after the caller's own next step.
  public func holdDownWaits(for gate: TestGate) { self.gate.withLock { $0 = gate } }

  /// How many times `holdDown()` was entered, whether or not its hold has taken effect.
  public var holdDownsEntered: Int { enteredCount.withLock { $0 } }

  public func holdDown() async {
    enteredCount.withLock { $0 += 1 }
    if let gate = gate.withLock({ $0 }) { try? await gate.wait() }
    recorded.withLock { $0.append(.holdDown) }
  }

  public func release(reconnect: Bool) {
    recorded.withLock { $0.append(.release(reconnect: reconnect)) }
  }
}
