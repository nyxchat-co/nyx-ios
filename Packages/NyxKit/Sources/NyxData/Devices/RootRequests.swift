import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// What a linked device asks the main device through: `RootRequests`, or a stand-in for a test.
public protocol MainDeviceAsking: Sendable {
  func ask(_ op: String, args: JSONObject, timeout: Duration) async -> RootRequests.Reply
  func askOnce(_ op: String, args: JSONObject, timeout: Duration) async -> RootRequests.Reply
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
  /// How many asks already taken are remembered with their answers.
  static let maxTaken = 64
  private static let askMaxAgeMs: Int64 = 10 * 60 * 1_000
  /// The asks whose outcome is kept: run twice, they make a second thing. Asking again for an
  /// invite code or a history code does no harm, so those are forgotten once answered.
  private static let makesSomething: Set<String> = [
    Ask.takeCode, Ask.createGroup, Ask.inviteGroup, Ask.acceptGroup,
  ]
  /// What the main device alone does at Maximum: an ask on the link pair, and the DID or the invite
  /// the main device makes right after it, would tie the two for the mediator.
  private static let mainOnlyAtMaximum: Set<String> = [
    Ask.showCode, Ask.takeCode, Ask.createGroup, Ask.acceptGroup, Ask.inviteGroup,
  ]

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
  /// The last asks taken, by the device that asked and the ask's id, oldest first: one under way is
  /// not run beside itself, and one that made something is answered again with its outcome and not
  /// run again. Nothing of what an ask made or was handed stays. For this process only.
  private var taken: [(key: String, answer: Task<Answer, Never>)] = []
  /// The asks of `askOnce` whose answer nobody has taken yet, by what they ask for.
  private var unanswered: [String: (id: String, atMs: Int64, answer: Answer?)] = [:]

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

  /// On a linked device: whether the main device is at Maximum, where it keeps `op` to itself, as
  /// far as it has said or this device's own raise has made it (`DeviceStore.mainLevel`). Its level
  /// decides, not ours, which never comes down by itself. Until either, it is asked and decides. A
  /// level that cannot be read is Maximum.
  private func mainKeeps(_ op: String) async -> Bool {
    guard Self.mainOnlyAtMaximum.contains(op) else { return false }
    do {
      return try await store.mainLevel() == PrivacyLevel.allCases.firstIndex(of: .maximum)
    } catch {
      return true
    }
  }

  /// Asks the main device to run `op` with `args`, and waits up to `timeout` for its answer. What
  /// the main device keeps to itself at its Maximum is answered here, and nothing is sent.
  public func ask(
    _ op: String, args: JSONObject = JSONObject(), timeout: Duration = RootRequests.timeout
  ) async -> Reply {
    if await mainKeeps(op) { return .failed(Self.errorMainOnly) }
    guard let main = ((try? await store.ownDevices()) ?? []).first(where: \.main) else {
      return .noMainDevice
    }
    let id = WireLimits.newID()
    await outbox.queueFor(
      deviceId: main.id, items: [LinkItems.ask(Ask(id: id, op: op, args: args))])
    return await reply(to: id, timeout: timeout)
  }

  /// Like `ask`, for what must not be done twice. The ask carries its time, `at`, and the main device
  /// can still serve it after the wait here ran out: until it is too old for that, the same `op` and
  /// `args` wait for that ask and send no other.
  public func askOnce(
    _ op: String, args: JSONObject, timeout: Duration = RootRequests.timeout
  ) async -> Reply {
    if await mainKeeps(op) { return .failed(Self.errorMainOnly) }
    guard let main = ((try? await store.ownDevices()) ?? []).first(where: \.main) else {
      return .noMainDevice
    }
    let nowMs = clock.currentTimeMillis
    unanswered = unanswered.filter { nowMs - $0.value.atMs <= Self.askMaxAgeMs }
    let what = "\(op) \(args.serialized() ?? "")"
    let id: String
    if let sent = unanswered[what] {
      if let answer = sent.answer {
        unanswered[what] = nil
        return Self.reply(answer)
      }
      id = sent.id
    } else {
      id = WireLimits.newID()
      unanswered[what] = (id, nowMs, nil)
      var args = args
      args.put("at", nowMs)
      await outbox.queueFor(
        deviceId: main.id, items: [LinkItems.ask(Ask(id: id, op: op, args: args))])
    }
    let reply = await reply(to: id, timeout: timeout)
    if case .timedOut = reply { return reply }
    if unanswered[what]?.id == id { unanswered[what] = nil }
    return reply
  }

  private func reply(to id: String, timeout: Duration) async -> Reply {
    let answer: Answer? = await withCheckedContinuation { continuation in
      if let what = unanswered.first(where: { $0.value.id == id })?.key,
        let ready = unanswered[what]?.answer
      {
        continuation.resume(returning: ready)
        return
      }
      if let ready = early.removeValue(forKey: id) {
        continuation.resume(returning: ready.answer)
        return
      }
      // The same ask can be waited for again before the first wait ended
      expire(id)
      waiting[id] = continuation
      Task { [weak self] in
        try? await Task.sleep(for: timeout)
        await self?.expire(id)
      }
    }
    guard let answer else { return .timedOut }
    return Self.reply(answer)
  }

  private static func reply(_ answer: Answer) -> Reply {
    if answer.ok { return .done(answer.result) }
    return .failed(answer.result.optString("error", fallback: errorFailed))
  }

  /// The main device answered.
  public func onAnswer(_ answer: Answer) {
    if let continuation = waiting.removeValue(forKey: answer.id) {
      continuation.resume(returning: answer)
    } else if let what = unanswered.first(where: { $0.value.id == answer.id })?.key {
      unanswered[what]?.answer = answer
    } else {
      // An answer for an `ask` that has not registered yet; one nobody asked for ages out
      let cutoff = now() - Self.timeout
      early = early.filter { $0.value.at > cutoff }
      if early.count < 16 { early[answer.id] = (answer, now()) }
    }
  }

  /// How many answers wait for an `ask` that has not registered, for the tests.
  var earlyCount: Int { early.count }

  /// The erase: the account the asks were made for is gone.
  public func forgetAll() { taken = [] }

  /// How many asks came again while their first run was under way or kept, for the tests.
  private(set) var repeats = 0

  /// How many asks are remembered with their answers, for the tests.
  var keptCount: Int { taken.count }

  /// The ids of the asks that wait for a late answer, for the tests.
  var unansweredIds: [String] { unanswered.values.map(\.id) }

  private func expire(_ id: String) {
    waiting.removeValue(forKey: id)?.resume(returning: nil)
  }

  /// An `ask` came from the linked device `from`: runs it and answers, whatever came of it. Only
  /// the main device does.
  public func take(from device: OwnDeviceRecord, _ ask: Ask) async {
    guard (try? await directory.isMain()) == true, !device.main else { return }
    let answer = await answerOnce(to: ask, of: device.id).value
    await outbox.queueFor(deviceId: device.id, items: [LinkItems.answer(answer)])
  }

  /// The answer of `ask`, run now unless it has been taken already: under way, or ended and
  /// kept. Nothing suspends between the look and the note.
  private func answerOnce(to ask: Ask, of deviceId: String) -> Task<Answer, Never> {
    let key = "\(deviceId) \(ask.id)"
    if let known = taken.first(where: { $0.key.utf8.elementsEqual(key.utf8) }) {
      repeats += 1
      return known.answer
    }
    let answer = Task {
      let answer = await run(ask)
      settle(answer, of: ask.op, under: key)
      return answer
    }
    taken.append((key, answer))
    if taken.count > Self.maxTaken { taken.removeFirst() }
    return answer
  }

  /// What stays of an ask that has ended: for one that made something its outcome, without what it
  /// made (an error's word at most); for the others nothing, so they run again.
  private func settle(_ answer: Answer, of op: String, under key: String) {
    guard let index = taken.firstIndex(where: { $0.key.utf8.elementsEqual(key.utf8) }) else {
      return
    }
    guard Self.makesSomething.contains(op) else {
      taken.remove(at: index)
      return
    }
    let outcome = answer.ok ? Answer(id: answer.id, ok: true, result: JSONObject()) : answer
    taken[index].answer = Task { outcome }
  }

  private func run(_ ask: Ask) async -> Answer {
    // Our own level, on the main device: a linked device may not know it, or not the rule, and a
    // level that cannot be read is Maximum
    if anonymity.isOn, Self.mainOnlyAtMaximum.contains(ask.op) {
      return failed(ask.id, Self.errorMainOnly)
    }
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
      // 1.0 sends no time with this ask
      if ask.args.has("at"), isStale(ask) { return failed(ask.id, Self.errorStale) }
      guard let name = ask.args.optNonEmptyString("name"),
        let groupId = await ops.createGroup(name: name, members: members(of: ask.args))
      else { return failed(ask.id, Self.errorFailed) }
      return done(ask.id, JSONObject(["group_id": .string(groupId)]))
    case Ask.inviteGroup:
      if isStale(ask) { return failed(ask.id, Self.errorStale) }
      let invited = members(of: ask.args)
      guard let groupId = ask.args.optNonEmptyString("group_id"), !invited.isEmpty,
        await ops.inviteToGroup(groupId, members: invited)
      else { return failed(ask.id, Self.errorFailed) }
      return done(ask.id, JSONObject())
    case Ask.acceptGroup:
      // `group_id` is the asker's row of the invite, the only thing a 1.0 device sends
      guard let inviteId = ask.args.optNonEmptyString("group_id"),
        await ops.acceptGroup(
          inviteId: inviteId, groupId: ask.args.optNonEmptyString("group"),
          inviterGroupDid: ask.args.optNonEmptyString("inviter"))
      else { return failed(ask.id, Self.errorFailed) }
      return done(ask.id, JSONObject())
    case Ask.history:
      guard let qr = await ops.history() else { return failed(ask.id, Self.errorFailed) }
      return done(ask.id, JSONObject(["qr": .string(qr)]))
    default:
      return failed(ask.id, Self.errorUnsupported)
    }
  }

  /// An `ask` can wait hours for this device, and the person has long given up on it by then.
  private func isStale(_ ask: Ask) -> Bool {
    let at = ask.args.optLong("at", fallback: 0)
    let (age, overflow) = clock.currentTimeMillis.subtractingReportingOverflow(at)
    return overflow || age.magnitude > UInt64(Self.askMaxAgeMs)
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
