import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol
import os

/// What a linked device asks the main device through: `RootRequests`, or a stand-in for a test.
public protocol MainDeviceAsking: Sendable {
  func ask(_ op: String, args: JSONObject, timeout: Duration) async -> RootRequests.Reply
  func askOnce(
    _ op: String, args: JSONObject, timeout: Duration,
    later: (@Sendable (RootRequests.Reply) async -> Void)?
  ) async -> RootRequests.Reply
}

extension MainDeviceAsking {
  public func askOnce(_ op: String, args: JSONObject, timeout: Duration) async
    -> RootRequests.Reply
  {
    await askOnce(op, args: args, timeout: timeout, later: nil)
  }
}

extension RootRequests: MainDeviceAsking {}

/// What the linked device's history is asked through: `RootRequests`, or a stand-in for a test.
public protocol HistoryAsking: Sendable {
  func askForHistory(byPerson: Bool, nowMs: Int64) async throws -> Bool
  func hurryHistory() async
  /// Nil when no answer came within `timeout`. `age` is how long ago it came.
  func historyAnswer(timeout: Duration) async -> (reply: RootRequests.Reply, age: Duration)?
}

extension RootRequests: HistoryAsking {}

/// How a linked device gets a new contact or group: it holds no root key and so cannot make a root,
/// so it asks the main device (`ask`) and the main device answers (`take`) with its existing use
/// case (navia's `docs/protocol.md`, 7.7, `ask`). The screen says "Waiting for your main device"
/// while it waits, and an answer that does not come in time is a `Reply.timedOut`. nyx-android's
/// `RootRequests`.
public actor RootRequests: AppLockCleanup {
  public enum Reply: Sendable, Equatable {
    case done(JSONObject)
    /// The main device answered that it could not.
    case failed(String)
    /// `askOnce` only: refused as `errorStale`, and the ask had lain too long to be served.
    case lapsed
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
  /// In an `errorStale` answer: the time of the main device, in unix milliseconds.
  public static let fieldNow = "now"
  /// In the answer to `announce`: the recipients whose list is still queued on the main device.
  public static let fieldOwed = "owed"
  /// In the answer to `announce`: the chat it announced. A name of its own, as the answer to
  /// `take-code` names a chat too.
  public static let fieldAnnounced = "announced"
  private static let announceKey = "\(Ask.announce) "
  private static let maxMembers = 100
  private static let historyAnswersKept = 8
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
  private let arrival: any HistoryArrival
  private let announced: @Sendable (_ conversationId: String, _ result: JSONObject) async -> Void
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
  private var unanswered: [String: Sent] = [:]
  /// How far the clock of the main device is ahead of ours, as its last `errorStale` told: what an
  /// ask says its time is goes by it.
  private var mainAheadMs: Int64 = 0
  /// What the lock ends, which it reaches without a hop to the actor.
  private nonisolated let beside = OSAllocatedUnfairLock(initialState: Beside())
  /// The locks the actor has cleared its own state for.
  private var seenLocks = 0
  private var announcements = 0

  /// An ask of `askOnce` on its way: its id, when it was made, by the wall clock and by `now`, and
  /// its answer to come, nil once it is forgotten.
  private struct Sent: Sendable {
    let id: String
    let atMs: Int64
    let made: ContinuousClock.Instant
    let answer = AsyncOneShot<Answer?>()
  }

  /// The `announce` asks being served, the last of each chat, and how often the app was locked.
  private struct Beside: Sendable {
    var locks = 0
    var chats: [CodeUnitKey: (number: Int, run: Task<Void, Never>)] = [:]
  }
  /// The answers for `historyAnswer`: one that nobody waits for is kept for the next that does.
  private var historyAnswers: [(answer: Answer, came: ContinuousClock.Instant)] = []
  private var historyWaiter: (number: Int, continuation: CheckedContinuation<Answer?, Never>)?
  private var historyWaits = 0

  public init(
    store: DeviceStore, directory: DeviceDirectory, outbox: SyncOutbox, ops: any RootOps,
    anonymity: any MaximumAnonymityRepository, arrival: any HistoryArrival,
    announced: @escaping @Sendable (String, JSONObject) async -> Void,
    now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
    clock: any NyxClock = SystemClock()
  ) {
    self.anonymity = anonymity
    self.arrival = arrival
    self.announced = announced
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
  /// `args` wait for that ask and send no other. `later` runs with an answer that comes after the
  /// wait. `at` is by the clock of the main device where that one has told it. An `announce` of
  /// another chat stays waited for however old it is: what waits on its answer has nothing else to
  /// bring it back before the next connect.
  public func askOnce(
    _ op: String, args: JSONObject, timeout: Duration = RootRequests.timeout,
    later: (@Sendable (Reply) async -> Void)?
  ) async -> Reply {
    dropLocked()
    if await mainKeeps(op) { return .failed(Self.errorMainOnly) }
    guard let main = ((try? await store.ownDevices()) ?? []).first(where: \.main) else {
      return .noMainDevice
    }
    let nowMs = clock.currentTimeMillis
    let what = "\(op) \(args.serialized() ?? "")"
    for (key, sent) in unanswered
    where nowMs - sent.atMs > Self.askMaxAgeMs
      && (key.utf8.elementsEqual(what.utf8) || !key.hasPrefix(Self.announceKey))
    {
      forget(key)
    }
    let sent: Sent
    if let known = unanswered[what] {
      sent = known
    } else {
      sent = Sent(id: WireLimits.newID(), atMs: nowMs, made: now())
      unanswered[what] = sent
      let (theirs, overflow) = nowMs.addingReportingOverflow(mainAheadMs)
      var args = args
      args.put("at", overflow ? nowMs : theirs)
      await outbox.queueFor(
        deviceId: main.id, items: [LinkItems.ask(Ask(id: sent.id, op: op, args: args))])
    }
    // Nil inside: forgotten while waited for
    let waited = try? await withTimeoutOrNil(timeout, clock: ContinuousClock()) {
      try await sent.answer.value()
    }
    guard let answer = waited ?? nil else {
      if let later { Task { await self.lateAnswer(to: what, sent, later) } }
      return .timedOut
    }
    forget(what, ifStill: sent.id)
    return aged(Self.reply(answer), sent)
  }

  private func lateAnswer(
    to what: String, _ sent: Sent, _ later: @Sendable (Reply) async -> Void
  ) async {
    guard let answer = try? await sent.answer.value() else { return }
    // Told: the next ask of the same is a new one
    forget(what, ifStill: sent.id)
    await later(aged(Self.reply(answer), sent))
  }

  /// `reply` to `sent`, as `lapsed` where it was refused as stale after it had lain too long.
  private func aged(_ reply: Reply, _ sent: Sent) -> Reply {
    guard case .failed(let error) = reply, KotlinText.equals(error, Self.errorStale),
      now() - sent.made > .milliseconds(Self.askMaxAgeMs)
    else { return reply }
    return .lapsed
  }

  private func forget(_ what: String) {
    unanswered.removeValue(forKey: what)?.answer.complete(nil)
  }

  private func forget(_ what: String, ifStill id: String) {
    if unanswered[what]?.id == id { forget(what) }
  }

  /// What a lock since the last look ended: the `announce` asks nobody answered, and what the main
  /// device told of its clock.
  private func dropLocked() {
    let locks = beside.withLock { $0.locks }
    if locks == seenLocks { return }
    seenLocks = locks
    mainAheadMs = 0
    for key in Array(unanswered.keys) where key.hasPrefix(Self.announceKey) { forget(key) }
  }

  /// The runs of `announce` end with the session: what waited for one is asked for again at the next
  /// connect.
  @MainActor public func onLocked() {
    let runs = beside.withLock { state in
      let runs = state.chats.values.map(\.run)
      state.locks += 1
      state.chats = [:]
      return runs
    }
    for run in runs { run.cancel() }
    // The asks name chats: they leave memory now, not at the next use
    Task { await self.dropLocked() }
  }

  /// Asks the main device for its history; false when there is none to ask. The answer is for
  /// `historyAnswer`: the ask lies at the mediator until the main device is opened, which can be
  /// long after this app was closed, so `HistoryArrival` keeps it.
  ///
  /// An ask that waits for nobody (`byPerson` false) dials no mailbox: it goes when the link of the
  /// pair comes up by itself. At Maximum it is only queued, whatever the pair is, so that no frame
  /// to the main device follows an unlock or a change of the network.
  public func askForHistory(byPerson: Bool, nowMs: Int64) async throws -> Bool {
    guard let main = try await store.ownDevices().first(where: \.main) else { return false }
    // A code that came late is dialled before another is asked for; a refusal says nothing of now
    dropLapsedCodes()
    if let late = historyAnswers.first(where: \.answer.ok) {
      historyAnswers = [late]
      return true
    }
    historyAnswers = []
    let ask = HistoryAsk(id: WireLimits.newID(), at: nowMs)
    // Kept first: the answer can come while the ask is still being sent
    try arrival.setAsk(ask)
    let send: SyncOutbox.Send = byPerson ? .now : anonymity.isOn ? .later : .unasked
    await outbox.queueFor(
      deviceId: main.id,
      items: [LinkItems.ask(Ask(id: ask.id, op: Ask.history, args: JSONObject()))], send: send)
    return true
  }

  /// The person waits for an ask that is out already: where it is still queued it goes now.
  public func hurryHistory() async {
    guard let main = ((try? await store.ownDevices()) ?? []).first(where: \.main) else { return }
    await outbox.queueFor(deviceId: main.id, items: [])
  }

  /// The answer to `askForHistory`, waited for up to `timeout`. A refusal counts only for the ask
  /// that is out; a code to dial is taken from the answer to any ask of this device: each opens the
  /// same transfer.
  public func historyAnswer(timeout: Duration) async -> (reply: Reply, age: Duration)? {
    dropLapsedCodes()
    if !historyAnswers.isEmpty {
      let kept = historyAnswers.removeFirst()
      return (Self.reply(kept.answer), now() - kept.came)
    }
    historyWaits += 1
    let number = historyWaits
    let answer: Answer? = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        endHistoryWait(historyWaiter?.number, with: nil)
        if Task.isCancelled {
          continuation.resume(returning: nil)
          return
        }
        historyWaiter = (number, continuation)
        Task { [weak self] in
          try? await Task.sleep(for: timeout)
          await self?.endHistoryWait(number, with: nil)
        }
      }
    } onCancel: {
      Task { await self.endHistoryWait(number, with: nil) }
    }
    return answer.map { (Self.reply($0), Duration.zero) }
  }

  /// The main device listens under a code for `TransferTiming.qrTtlSeconds`: an older one opens
  /// nothing.
  private func dropLapsedCodes() {
    let lapsed = now() - .seconds(TransferTiming.qrTtlSeconds)
    historyAnswers.removeAll { $0.answer.ok && $0.came <= lapsed }
  }

  private func endHistoryWait(_ number: Int?, with answer: Answer?) {
    guard let waiter = historyWaiter, waiter.number == number else { return }
    historyWaiter = nil
    waiter.continuation.resume(returning: answer)
  }

  private func takeHistory(_ answer: Answer) {
    if let waiter = historyWaiter {
      endHistoryWait(waiter.number, with: answer)
      return
    }
    // The ask is answered: once this code is too old, the next try asks anew
    if answer.ok, answer.id == (try? arrival.ask())?.id { try? arrival.setAsk(nil) }
    historyAnswers.append((answer, now()))
    if historyAnswers.count > Self.historyAnswersKept { historyAnswers.removeFirst() }
  }

  private func isHistory(_ answer: Answer) -> Bool {
    if answer.ok && answer.result.optNonEmptyString("qr") != nil { return true }
    return answer.id == (try? arrival.ask())?.id
  }

  private func reply(to id: String, timeout: Duration) async -> Reply {
    let answer: Answer? = await withCheckedContinuation { continuation in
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

  /// The main device answered. A `done` that names the chat it announced counts for that chat also
  /// where nobody waits for it any more, as after a lock.
  public func onAnswer(_ answer: Answer) async {
    dropLocked()
    if let continuation = waiting.removeValue(forKey: answer.id) {
      continuation.resume(returning: answer)
    } else if let sent = unanswered.values.first(where: { $0.id.utf8.elementsEqual(answer.id.utf8) }
    ) {
      // Only an ask that is young says something of the clocks now
      if now() - sent.made <= .milliseconds(Self.askMaxAgeMs) { tellTime(answer) }
      sent.answer.complete(answer)
    } else if isHistory(answer) {
      takeHistory(answer)
    } else {
      // An answer for an `ask` that has not registered yet; one nobody asked for ages out
      let cutoff = now() - Self.timeout
      early = early.filter { $0.value.at > cutoff }
      if early.count < 16 { early[answer.id] = (answer, now()) }
      if answer.ok, let conversationId = answer.result.optNonEmptyString(Self.fieldAnnounced) {
        await announced(conversationId, answer.result)
      }
    }
  }

  private func tellTime(_ answer: Answer) {
    guard !answer.ok,
      KotlinText.equals(answer.result.optString("error", fallback: ""), Self.errorStale),
      answer.result.has(Self.fieldNow)
    else { return }
    let (ahead, overflow) = answer.result.optLong(Self.fieldNow, fallback: 0)
      .subtractingReportingOverflow(clock.currentTimeMillis)
    if !overflow { mainAheadMs = ahead }
  }

  /// How many answers wait for an `ask` that has not registered, for the tests.
  var earlyCount: Int { early.count }

  /// The erase: the account the asks were made for is gone, and so is what answered them.
  public func forgetAll() {
    taken = []
    early = [:]
    for key in Array(unanswered.keys) { forget(key) }
    mainAheadMs = 0
    historyAnswers = []
    endHistoryWait(historyWaiter?.number, with: nil)
    for continuation in waiting.values { continuation.resume(returning: nil) }
    waiting = [:]
  }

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
    if KotlinText.equals(ask.op, Ask.announce) { return announceBeside(ask, from: device) }
    let answer = await answerOnce(to: ask, of: device.id).value
    await outbox.queueFor(deviceId: device.id, items: [LinkItems.answer(answer)])
  }

  /// An `announce` sends to every contact of a chat and waits for each: not in the way of what else
  /// arrives. One of a chat runs at a time. It makes nothing, so one that comes again runs again.
  private func announceBeside(_ ask: Ask, from device: OwnDeviceRecord) {
    let chat = CodeUnitKey(ask.args.optString("conv", fallback: ""))
    announcements += 1
    let number = announcements
    beside.withLock { state in
      let before = state.chats[chat]?.run
      let locks = state.locks
      let run = Task {
        await before?.value
        await self.serveAnnounce(ask, to: device, since: locks)
        self.announceEnded(chat, number)
      }
      state.chats[chat] = (number, run)
    }
  }

  private func serveAnnounce(_ ask: Ask, to device: OwnDeviceRecord, since locks: Int) async {
    guard !Task.isCancelled, beside.withLock({ $0.locks }) == locks else { return }
    // Removed since the ask was queued: nothing leaves for it
    let listed = (try? await store.ownDevices()) ?? []
    guard listed.contains(where: { $0.id.utf8.elementsEqual(device.id.utf8) }) else { return }
    let answer = await run(ask)
    guard !Task.isCancelled, beside.withLock({ $0.locks }) == locks else { return }
    await outbox.queueFor(deviceId: device.id, items: [LinkItems.answer(answer)])
  }

  private nonisolated func announceEnded(_ chat: CodeUnitKey, _ number: Int) {
    beside.withLock { state in
      if state.chats[chat]?.number == number { state.chats[chat] = nil }
    }
  }

  /// Returns once no `announce` runs, for the tests.
  func announcementsEnd() async {
    while let run = beside.withLock({ $0.chats.values.first?.run }) { await run.value }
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
      if ask.args.has("at"), isStale(ask) { return stale(ask.id) }
      guard let name = ask.args.optNonEmptyString("name"),
        let groupId = await ops.createGroup(name: name, members: members(of: ask.args))
      else { return failed(ask.id, Self.errorFailed) }
      return done(ask.id, JSONObject(["group_id": .string(groupId)]))
    case Ask.inviteGroup:
      if isStale(ask) { return stale(ask.id) }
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
    case Ask.announce:
      // A frame to one chat alone would tell the mediator which pair it is: at Maximum a list waits
      // for a frame of its chat
      if anonymity.isOn { return failed(ask.id, Self.errorMainOnly) }
      // One asked long ago: the device that asked may be closed, and the list would leave for
      // nothing and wake its contacts
      if isStale(ask) { return stale(ask.id) }
      guard let conversationId = ask.args.optNonEmptyString("conv") else {
        return failed(ask.id, Self.errorFailed)
      }
      // Nor does a chat that still speaks from its mailbox send a list by itself: the ask would
      // tie the mailbox to the account
      if await ops.staysOffMain(conversationId: conversationId) {
        return failed(ask.id, Self.errorMainOnly)
      }
      do {
        let owed = try await ops.announce(conversationId: conversationId)
        let chat = JSONValue.string(conversationId)
        let result: JSONObject =
          owed.isEmpty
          ? JSONObject([Self.fieldAnnounced: chat])
          : JSONObject([
            Self.fieldAnnounced: chat,
            Self.fieldOwed: .array(JSONArray(owed.map { .string($0) })),
          ])
        return done(ask.id, result)
      } catch {
        log.warning("A chat was not announced (\(errorTypeName(error)))")
        return failed(ask.id, Self.errorFailed)
      }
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

  /// Tells the time here with the refusal, by which the next ask can name its own: two clocks far
  /// apart would refuse for ever.
  private func stale(_ id: String) -> Answer {
    Answer(
      id: id, ok: false,
      result: JSONObject([
        "error": .string(Self.errorStale), Self.fieldNow: .integer(clock.currentTimeMillis),
      ]))
  }
}
