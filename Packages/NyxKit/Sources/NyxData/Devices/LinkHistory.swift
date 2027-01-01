import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol

/// The main device's side of the optional history transfer (navia's `docs/protocol.md`, 7.7,
/// "Linking, in order"): the existing LAN transfer with this device as the sender. The linked
/// device asks for it over the link pair (`ask` with `history`), and the answer carries the QR text
/// that the camera would have carried, so no digits are compared. It serves one device at a time.
public actor HistoryServer {
  private let sessions: any TransferSessions
  private let archive: any LinkArchive
  private let directory: DeviceDirectory
  private let log = NyxLog(.chat)
  private var serving = false

  public init(
    sessions: any TransferSessions, archive: any LinkArchive, directory: DeviceDirectory
  ) {
    self.sessions = sessions
    self.archive = archive
    self.directory = directory
  }

  /// The QR text for the linked device to dial, or nil when this is not the main device, one
  /// transfer is running, or there is no LAN to listen on.
  public func open() async -> String? {
    guard (try? await directory.isMain()) == true, !serving else { return nil }
    serving = true
    let sender = sessions.newSender(skipSas: true)
    let qr: String
    do {
      qr = try await sender.open()
    } catch {
      sender.cancel()
      serving = false
      return nil
    }
    Task { await serve(sender) }
    return qr
  }

  private func serve(_ sender: any TransferSender) async {
    do {
      let link = try await sender.awaitChannel()
      defer { link.key.wipe() }
      _ = await archive.createHistory(output: link.stream, key: link.key)
      _ = await sender.awaitImported(timeout: TransferTiming.importAck)
    } catch is CancellationError {
    } catch is DeviceTransferException {
      log.debug("The history transfer ended early")
    } catch {
      log.warning("The history transfer failed: \(errorTypeName(error))")
    }
    sender.cancel()
    serving = false
  }
}

/// The session's `FetchHistoryUseCase`, found at each call: `OwedHistory` outlives a session.
public struct SessionHistoryFetcher: HistoryFetcher {
  private let resolve: @Sendable () -> any HistoryFetcher

  public init(_ resolve: @escaping @Sendable () -> any HistoryFetcher) {
    self.resolve = resolve
  }

  public func fetch(
    answerWithin: Duration, byPerson: Bool, mayDial: @escaping @Sendable () -> Bool,
    onReceiving: @escaping @Sendable () -> Void
  ) async -> HistoryFetchOutcome {
    await resolve().fetch(
      answerWithin: answerWithin, byPerson: byPerson, mayDial: mayDial, onReceiving: onReceiving)
  }

  public func askNow() async {
    await resolve().askNow()
  }
}

/// The linked device's side: asks the main device for the history, dials the code it answers and
/// files what arrives. The device needs to be on the same private network as the main device; the
/// history goes no other way. `OwedHistory` says when to try.
public actor FetchHistoryUseCase: HistoryFetcher {
  /// How long an ask with no answer stands before another goes, across restarts too. Each one is a
  /// frame on the link pair, at Maximum as well, and the main device finds all of them when it is
  /// opened, and for the first listens on the network for two minutes.
  static let askStandsMs: Int64 = 6 * 60 * 60 * 1_000

  private let requests: any HistoryAsking
  private let sessions: any TransferSessions
  private let archive: any LinkArchive
  private let arrival: any HistoryArrival
  private let applyParked: @Sendable () async throws -> Void
  private let workHold: BackupWorkHold
  private let clock: any NyxClock
  /// An ask is made or hurried by one caller at a time, or the wish of the person would send a
  /// second one.
  private let asking = AsyncLock()
  private let log = NyxLog(.chat)

  /// The code of a main device that could not be reached. It listens under it until the code runs
  /// out, so while it is younger than that it is dialled again before another is asked for.
  private var held: Code?
  private var dialling = false
  /// A code of an account that was erased while it was dialled is not held.
  private var erases = 0
  /// The time that passed here: the clocks of the two devices may differ, and this one may be set.
  private let elapsed: @Sendable () -> Duration

  /// - Parameter applyParked: applies the ops that waited for a message the history brought.
  public init<Timer: Clock>(
    requests: any HistoryAsking, sessions: any TransferSessions, archive: any LinkArchive,
    arrival: any HistoryArrival, applyParked: @escaping @Sendable () async throws -> Void,
    workHold: BackupWorkHold, clock: any NyxClock = SystemClock(),
    timer: Timer = ContinuousClock()
  ) where Timer.Duration == Duration {
    self.requests = requests
    self.sessions = sessions
    self.archive = archive
    self.arrival = arrival
    self.applyParked = applyParked
    self.workHold = workHold
    self.clock = clock
    let start = timer.now
    elapsed = { start.duration(to: timer.now) }
  }

  public func fetch(
    answerWithin: Duration, byPerson: Bool, mayDial: @escaping @Sendable () -> Bool,
    onReceiving: @escaping @Sendable () -> Void
  ) async -> HistoryFetchOutcome {
    guard await sessions.hasLocalNetwork() else { return .notOnNetwork }
    if let outcome = await attempt(answerWithin, byPerson, mayDial, onReceiving) { return outcome }
    // Once: a main device that keeps answering with dead codes is left alone like one that cannot
    // listen
    return await attempt(answerWithin, byPerson, mayDial, onReceiving) ?? .notOnNetwork
  }

  /// Nil when nobody listens under the code that was dialled.
  private func attempt(
    _ answerWithin: Duration, _ byPerson: Bool, _ mayDial: @escaping @Sendable () -> Bool,
    _ onReceiving: @escaping @Sendable () -> Void
  ) async -> HistoryFetchOutcome? {
    if let held, isFresh(held) { return await dial(held, mayDial, onReceiving) }
    held = nil
    do {
      guard try await ask(byPerson: byPerson) else { return .noMainDevice }
    } catch {
      log.warning("The history was not asked for: \(errorTypeName(error))")
      return .failed
    }
    guard let (reply, age) = await requests.historyAnswer(timeout: answerWithin) else {
      return .mainAway
    }
    do {
      try arrival.setAsk(nil)
    } catch {
      log.warning("The ask for the history was not cleared: \(errorTypeName(error))")
    }
    switch reply {
    case .done(let result):
      guard let qr = result.optNonEmptyString("qr") else { return .failed }
      return await dial(Code(qr: qr, came: elapsed() - age), mayDial, onReceiving)
    case .noMainDevice: return .noMainDevice
    case .timedOut: return .mainAway
    case .failed, .lapsed: return .notOnNetwork
    }
  }

  public func askNow() async {
    if let held, isFresh(held) { return }
    guard !dialling, await sessions.hasLocalNetwork() else { return }
    _ = try? await ask(byPerson: true)
  }

  /// False when there is no main device to ask.
  private func ask(byPerson: Bool) async throws -> Bool {
    try await asking.withLock {
      let now = clock.currentTimeMillis
      if let asked = try arrival.ask(), (0...Self.askStandsMs).contains(now - asked.at) {
        if byPerson { await requests.hurryHistory() }
        return true
      }
      return try await requests.askForHistory(byPerson: byPerson, nowMs: now)
    }
  }

  /// The erase of the phone: the code is of the main device of the account that is going.
  public func forget() {
    held = nil
    erases += 1
  }

  private struct Code {
    let qr: String
    /// When it came, by `elapsed`.
    let came: Duration
  }

  /// Whether the main device can still be listening under `code`.
  private func isFresh(_ code: Code) -> Bool {
    elapsed() - code.came < .seconds(TransferTiming.qrTtlSeconds)
  }

  private func dial(
    _ code: Code, _ mayDial: @Sendable () -> Bool,
    _ onReceiving: @escaping @Sendable () -> Void
  ) async -> HistoryFetchOutcome? {
    guard mayDial() else {
      held = code
      return .mainAway
    }
    held = nil
    dialling = true
    let erasesBefore = erases
    // The lock's close of the session waits for a transfer, and not for an ask with no answer
    workHold.acquire()
    defer {
      dialling = false
      workHold.release()
    }
    let receiver = sessions.newReceiver(skipSas: true)
    do {
      // The stream is read with calls that a lock ends only by closing the connection under them
      return try await withTaskCancellationHandler {
        try await receive(receiver, code.qr, onReceiving)
      } onCancel: {
        receiver.cancel()
      }
    } catch let error as DeviceTransferException {
      receiver.cancel()
      switch error.failure {
      case .unreachable:
        if erases == erasesBefore, isFresh(code) { held = code }
        return .unreachable
      // The main device closed the session it opened for this code
      case .refused: return nil
      case .invalidQr, .noNetwork: return .notOnNetwork
      default: return .failed
      }
    } catch {
      receiver.cancel()
      return .failed
    }
  }

  private func receive(
    _ receiver: any TransferReceiver, _ qr: String,
    _ onReceiving: @escaping @Sendable () -> Void
  ) async throws -> HistoryFetchOutcome {
    try await receiver.connect(qr: qr)
    let link = try await receiver.awaitChannel()
    defer { link.key.wipe() }
    onReceiving()
    // The main device can serve again while this one files what it gave
    let filed = await archive.restoreHistory(
      input: link.stream, key: link.key, onTaken: { receiver.cancel() })
    try Task.checkCancellation()
    if case .failed(let failure) = filed {
      receiver.cancel()
      return failure == .noSpace ? .noSpace : .failed
    }
    try await applyParked()
    try arrival.markArrived()
    return .done
  }
}
