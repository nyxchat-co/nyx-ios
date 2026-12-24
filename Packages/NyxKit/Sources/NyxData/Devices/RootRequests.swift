import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// What a linked device asks the main device through: `RootRequests`, or a stand-in for a test.
public protocol MainDeviceAsking: Sendable {
  func ask(_ op: String, args: JSONObject, timeout: Duration) async -> RootRequests.Reply
}

extension RootRequests: MainDeviceAsking {}

/// How a linked device gets a new contact or group: it holds no root key and so cannot make a root,
/// so it asks the main device (`ask`) and the main device answers (`take`) with its existing use
/// case (navia's `docs/protocol.md`, 7.7, `ask`). The screen says "Waiting for your main device"
/// while it waits, and an answer that does not come in time is a `Reply.timedOut`. nyx-android's
/// `RootRequests`.
public actor RootRequests {
  public enum Reply: Sendable, Equatable {
    case done(JSONObject)
    /// The main device answered that it could not.
    case failed(String)
    /// This device is not a linked one: it has no main device to ask.
    case noMainDevice
    /// No answer came: the main device is off or out of reach.
    case timedOut
  }

  public static let timeout: Duration = .seconds(60)
  public static let errorFailed = "failed"
  public static let errorUnsupported = "unsupported"
  public static let errorInvalid = "invalid"
  public static let errorKnown = "known"
  /// The main device does this only when the person asks it there.
  public static let errorMainOnly = "main-only"
  /// The request was made too long ago by the clock of the main device, or ahead of it.
  public static let errorStale = "stale"
  private static let maxMembers = 100
  /// An `ask` can wait hours for this device, and the person has long given up on the invite then.
  private static let inviteMaxAgeMs: Int64 = 10 * 60 * 1_000

  private let store: DeviceStore
  private let directory: DeviceDirectory
  private let outbox: SyncOutbox
  private let ops: any RootOps
  private let anonymity: any MaximumAnonymityRepository
  private let now: @Sendable () -> ContinuousClock.Instant
  private let clock: any NyxClock
  private let log = NyxLog(.chat)

  private var waiting: [String: CheckedContinuation<Answer?, Never>] = [:]
  private var early: [String: (answer: Answer, at: ContinuousClock.Instant)] = [:]

  public init(
    store: DeviceStore, directory: DeviceDirectory, outbox: SyncOutbox, ops: any RootOps,
    anonymity: any MaximumAnonymityRepository,
    now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
    clock: any NyxClock = SystemClock()
  ) {
    self.anonymity = anonymity
    self.clock = clock
    self.now = now
    self.store = store
    self.directory = directory
    self.outbox = outbox
    self.ops = ops
  }

  /// Asks the main device to run `op` with `args`, and waits up to `timeout` for its answer.
  public func ask(
    _ op: String, args: JSONObject = JSONObject(), timeout: Duration = RootRequests.timeout
  ) async -> Reply {
    guard let main = ((try? await store.ownDevices()) ?? []).first(where: \.main) else {
      return .noMainDevice
    }
    let id = WireLimits.newID()
    await outbox.queueFor(
      deviceId: main.id, items: [LinkItems.ask(Ask(id: id, op: op, args: args))])
    let answer: Answer? = await withCheckedContinuation { continuation in
      if let ready = early.removeValue(forKey: id) {
        continuation.resume(returning: ready.answer)
        return
      }
      waiting[id] = continuation
      Task { [weak self] in
        try? await Task.sleep(for: timeout)
        await self?.expire(id)
      }
    }
    guard let answer else { return .timedOut }
    if answer.ok { return .done(answer.result) }
    return .failed(answer.result.optString("error", fallback: Self.errorFailed))
  }

  /// The main device answered.
  public func onAnswer(_ answer: Answer) {
    if let continuation = waiting.removeValue(forKey: answer.id) {
      continuation.resume(returning: answer)
    } else {
      // An answer for an `ask` that has not registered yet; one nobody asked for ages out
      let cutoff = now() - Self.timeout
      early = early.filter { $0.value.at > cutoff }
      if early.count < 16 { early[answer.id] = (answer, now()) }
    }
  }

  /// How many answers wait for an `ask` that has not registered, for the tests.
  var earlyCount: Int { early.count }

  private func expire(_ id: String) {
    waiting.removeValue(forKey: id)?.resume(returning: nil)
  }

  /// An `ask` came from the linked device `from`: runs it and answers, whatever came of it. Only
  /// the main device does.
  public func take(from device: OwnDeviceRecord, _ ask: Ask) async {
    guard (try? await directory.isMain()) == true, !device.main else { return }
    let answer = await run(ask)
    await outbox.queueFor(deviceId: device.id, items: [LinkItems.answer(answer)])
  }

  private func run(_ ask: Ask) async -> Answer {
    switch ask.op {
    case Ask.showCode:
      guard let code = await ops.showCode() else { return failed(ask.id, Self.errorFailed) }
      return done(ask.id, JSONObject(["code": .string(code)]))
    case Ask.takeCode:
      guard let code = ask.args.optNonEmptyString("code") else {
        return failed(ask.id, Self.errorFailed)
      }
      switch await ops.takeCode(code) {
      case .sent(let conv): return done(ask.id, JSONObject(["conv": .string(conv)]))
      case .invalid: return failed(ask.id, Self.errorInvalid)
      case .known: return failed(ask.id, Self.errorKnown)
      case .failed: return failed(ask.id, Self.errorFailed)
      }
    case Ask.createGroup:
      guard let name = ask.args.optNonEmptyString("name"),
        let groupId = await ops.createGroup(name: name, members: members(of: ask.args))
      else { return failed(ask.id, Self.errorFailed) }
      return done(ask.id, JSONObject(["group_id": .string(groupId)]))
    case Ask.inviteGroup:
      // The request on the link pair and the invite on the contact's mailbox would tie the two for
      // the mediator
      if anonymity.isOn { return failed(ask.id, Self.errorMainOnly) }
      let at = ask.args.optLong("at", fallback: 0)
      let now = clock.currentTimeMillis
      guard max(now, at) - min(now, at) <= Self.inviteMaxAgeMs else {
        return failed(ask.id, Self.errorStale)
      }
      let invited = members(of: ask.args)
      guard let groupId = ask.args.optNonEmptyString("group_id"), !invited.isEmpty,
        await ops.inviteToGroup(groupId, members: invited)
      else { return failed(ask.id, Self.errorFailed) }
      return done(ask.id, JSONObject())
    case Ask.acceptGroup:
      guard let groupId = ask.args.optNonEmptyString("group_id"), await ops.acceptGroup(groupId)
      else { return failed(ask.id, Self.errorFailed) }
      return done(ask.id, JSONObject())
    case Ask.history:
      guard let qr = await ops.history() else { return failed(ask.id, Self.errorFailed) }
      return done(ask.id, JSONObject(["qr": .string(qr)]))
    default:
      return failed(ask.id, Self.errorUnsupported)
    }
  }

  private func members(of args: JSONObject) -> [String] {
    guard let array = args.optJSONArray("members") else { return [] }
    return (0..<min(array.count, Self.maxMembers)).compactMap { array.optNonEmptyString($0) }
  }

  private func done(_ id: String, _ result: JSONObject) -> Answer {
    Answer(id: id, ok: true, result: result)
  }

  private func failed(_ id: String, _ error: String) -> Answer {
    Answer(id: id, ok: false, result: JSONObject(["error": .string(error)]))
  }
}
