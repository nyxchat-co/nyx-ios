import Foundation
import NyxAttachments
import NyxDomain
import NyxTestSupport
import NyxTor
import Testing
import os

@testable import NyxWhistle

/// The loops and the turns that run the whistle lane's transfers, over links that are down until a
/// test brings them up. The port of nyx-android's `WhistleTransfersTest`; the runner is a fake that
/// records each pass, the accounts' links a fake that records each dial.
@Suite(.timeLimit(.minutes(1)))
struct WhistleTransfersTests {
  let passes = FakePasses()
  let accounts = FakeAccounts()
  let session = FakeSessionUsable()
  let visibility = FakeVisibility(visible: true)
  let tor = FakeWhistleTor(status: .ready)
  let clock = TestClock()
  /// The clock of the gaps between turns, apart from the retries'.
  let gaps = TestClock()
  let maximum = OSAllocatedUnfairLock(initialState: true)
  let mainSending = OSAllocatedUnfairLock(initialState: false)
  let transfers: Box

  /// Keeps the transfers alive: its tasks hold it weakly.
  final class Box: Sendable {
    let value: WhistleTransfers

    init(_ value: WhistleTransfers) { self.value = value }
  }

  init() {
    let passes = passes
    let accounts = accounts
    let maximum = maximum
    let mainSending = mainSending
    transfers = Box(
      WhistleTransfers(
        runner: { passes }, session: session, visibility: visibility,
        authentications: { accounts.authentications() },
        awaitUp: { await accounts.awaitUp($0) }, giveUp: { accounts.drop($0) },
        thread: { accounts.thread($0) },
        maximum: { maximum.withLock { $0 } }, mainSending: { mainSending.withLock { $0 } },
        turns: ChatTurns(clock: gaps, randomUnit: { 0.5 }), tor: tor, clock: clock))
  }

  var driver: WhistleTransfers { transfers.value }

  static let mailboxes = ["mail-1", "mail-2"]
  static let whistles = ["whistle-1", "whistle-2"]

  /// Waits until `run` has been recorded `count` times.
  func ran(_ run: String, _ count: Int = 1) async -> Bool {
    await waitUntil { passes.runs.filter { $0 == run }.count >= count }
  }

  func count(_ run: String) -> Int { passes.runs.filter { $0 == run }.count }

  var sends: [String] { passes.runs.filter { $0.hasSuffix(":send") } }

  /// Gives a pass that should not happen time to show itself.
  func settle() async throws {
    try await Task.sleep(for: .milliseconds(60))
  }

  /// Lets the gap before the next turn pass.
  func passGap() async {
    #expect(await gaps.waitForSleepers(1))
    gaps.advance(by: .seconds(30))
  }

  /// The chats dialled, once `count` accounts have been.
  func dialled(_ count: Int) async -> [String] {
    #expect(await waitUntil { accounts.dialled.count >= count })
    return accounts.dialled
  }

  /// Holds each send pass until the returned gate of its chat is opened.
  func holdSends() -> [String: TestGate] {
    let gates = Dictionary(
      uniqueKeysWithValues: (Self.mailboxes + Self.whistles).map { ($0, TestGate()) })
    passes.script = { conversation, phases in
      if phases == WhistleTransfers.sendPhases { try await gates[conversation]?.wait() }
      return .done
    }
    return gates
  }

  static func chat(of did: String) -> String { String(did.dropFirst("did:".count)) }

  static func did(_ chat: String) -> String { "did:\(chat)" }

  // MARK: Turns

  @Test("should upload the copies of a share one chat after another, their links down at first")
  func shareGoesOneChatAtATime() async throws {
    // Given - two mailboxes whose links are down, their copies ready
    let gates = holdSends()
    passes.working = Set(Self.mailboxes)

    // When
    for chat in Self.mailboxes { driver.kick(conversationId: chat, for: .queued) }
    try await settle()
    #expect(accounts.dialled.isEmpty)
    await passGap()

    // Then - the turn brings up one link alone, and sends nothing while it is down
    let first = Self.chat(of: await dialled(1)[0])
    let second = first == "mail-1" ? "mail-2" : "mail-1"
    try await settle()
    #expect(accounts.dialled == [Self.did(first)])
    #expect(sends.isEmpty)

    // When - both links authenticate
    accounts.bringUp(Self.did(first))
    accounts.bringUp(Self.did(second))

    // Then - the first uploads, and the second waits for its upload to end
    #expect(await ran("\(first):send"))
    gaps.advance(by: .seconds(120))
    try await settle()
    #expect(sends == ["\(first):send"])

    // When - the first ends
    gates[first]?.open()

    // Then - the second goes a gap after it
    try await settle()
    #expect(count("\(second):send") == 0)
    await passGap()
    #expect(await ran("\(second):send"))
    gates[second]?.open()
  }

  @Test("should start no queued upload on the links that authenticate together")
  func authenticationsTakeTurns() async throws {
    // Given
    let gates = holdSends()
    driver.resume()
    #expect(await waitUntil { passes.listed >= 1 })
    passes.working = Set(Self.mailboxes)

    // When
    for chat in Self.mailboxes { accounts.bringUp(Self.did(chat)) }

    // Then - nothing before a gap, then one chat
    try await settle()
    #expect(sends.isEmpty)
    await passGap()
    #expect(await waitUntil { sends.count == 1 })
    try await settle()
    #expect(sends.count == 1)
    for gate in gates.values { gate.open() }
    await passGap()
    #expect(await waitUntil { Set(sends) == ["mail-1:send", "mail-2:send"] })
  }

  @Test("should take every chat through the turns after a PIN, preparing all at once")
  func pinTakesTurns() async throws {
    // Given - both links up
    for chat in Self.mailboxes { accounts.up(Self.did(chat)) }
    passes.working = Set(Self.mailboxes)

    // When
    driver.resume()

    // Then
    #expect(await ran("mail-1:prepare"))
    #expect(await ran("mail-2:prepare"))
    try await settle()
    #expect(sends.isEmpty)
    await passGap()
    #expect(await waitUntil { sends.count == 1 })
    try await settle()
    #expect(sends.count == 1)
    await passGap()
    #expect(await waitUntil { Set(sends) == ["mail-1:send", "mail-2:send"] })
  }

  @Test("should run mailboxes side by side below Maximum, and whistle accounts one at a time")
  func belowMaximum() async throws {
    // Given
    maximum.withLock { $0 = false }
    let gates = holdSends()
    passes.working = Set(Self.mailboxes + Self.whistles)
    for chat in Self.mailboxes + Self.whistles { accounts.up(Self.did(chat)) }

    // When
    for chat in Self.mailboxes + Self.whistles { driver.kick(conversationId: chat, for: .queued) }

    // Then - no gap for the mailboxes, both at once
    #expect(await ran("mail-1:send"))
    #expect(await ran("mail-2:send"))
    #expect(sends.filter { $0.hasPrefix("whistle") }.isEmpty)
    await passGap()
    #expect(await waitUntil { sends.filter { $0.hasPrefix("whistle") }.count == 1 })
    gaps.advance(by: .seconds(120))
    try await settle()
    #expect(sends.filter { $0.hasPrefix("whistle") }.count == 1)
    for gate in gates.values { gate.open() }
    await passGap()
    #expect(await waitUntil { sends.filter { $0.hasPrefix("whistle") }.count == 2 })
  }

  @Test("should give no turn to a chat that is only being prepared")
  func preparationHoldsNoTurn() async throws {
    // Given - mail-1 has nothing for the network yet
    passes.idle = ["mail-1"]
    passes.working = Set(Self.mailboxes)

    // When
    driver.kick(conversationId: "mail-1", for: .queued)
    #expect(await ran("mail-1:prepare"))
    driver.kick(conversationId: "mail-2", for: .queued)
    await passGap()

    // Then - the only dial is mail-2's
    #expect(await dialled(1) == [Self.did("mail-2")])
    try await settle()
    #expect(sends.isEmpty)
  }

  @Test("should end a turn whose link does not come up, and take another when it authenticates")
  func deadLinkEndsTheTurn() async throws {
    // Given
    passes.working = ["mail-1"]
    driver.kick(conversationId: "mail-1", for: .queued)
    await passGap()
    #expect(await dialled(1) == [Self.did("mail-1")])

    // When - the wait runs out
    accounts.giveUp(Self.did("mail-1"))

    // Then - nothing went; the next chat has its turn
    passes.working = ["mail-2"]
    accounts.up(Self.did("mail-2"))
    driver.kick(conversationId: "mail-2", for: .queued)
    await passGap()
    #expect(await ran("mail-2:send"))
    #expect(count("mail-1:send") == 0)

    // When - the first link authenticates later
    passes.working = ["mail-1"]
    accounts.bringUp(Self.did("mail-1"))
    await passGap()

    // Then
    #expect(await ran("mail-1:send"))
  }

  @Test(
    "should drop the dial of a turn that found no link while Tor is down, and of no other",
    arguments: ["mail-1", "whistle-1"], [false, true])
  func dropsTheDialWithoutTor(chat: String, torDown: Bool) async throws {
    // Given
    if torDown { tor.set(.off) }
    passes.working = [chat]
    driver.kick(conversationId: chat, for: .queued)
    await passGap()
    #expect(await dialled(1) == [Self.did(chat)])

    // When - the wait runs out
    accounts.giveUp(Self.did(chat))

    // Then - a link left dialling would come up with every other one as Tor returns
    if torDown {
      #expect(await waitUntil { accounts.dropped == [Self.did(chat)] })
    } else {
      try await settle()
      #expect(accounts.dropped.isEmpty)
    }
  }

  @Test("should take a chat up again after a turn that found no link, later each time")
  func comesAgain() async throws {
    // Given - a turn whose link does not come up
    passes.working = ["mail-1"]
    driver.kick(conversationId: "mail-1", for: .queued)
    await passGap()
    #expect(await dialled(1) == [Self.did("mail-1")])
    accounts.giveUp(Self.did("mail-1"))

    // When - the first wait passes
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(30))
    await passGap()

    // Then
    #expect(await dialled(2).count == 2)

    // When - it finds none again
    accounts.giveUp(Self.did("mail-1"))
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(59))
    gaps.advance(by: .seconds(120))
    try await settle()

    // Then - the second wait is twice as long
    #expect(accounts.dialled.count == 2)
    clock.advance(by: .seconds(1))
    #expect(await dialled(3).count == 3)
  }

  @Test("should keep a send by hand out of the turns until it has left")
  func byHandUntilItLeft() async throws {
    // Given - sent by hand, the link not up in time
    passes.working = ["mail-1"]
    driver.kick(conversationId: "mail-1", for: .sentByHand)
    #expect(await ran("mail-1:send"))
    #expect(await dialled(1).contains(Self.did("mail-1")))
    try await settle()
    accounts.giveUp(Self.did("mail-1"))
    try await settle()
    let before = count("mail-1:send")

    // When - the link authenticates later
    accounts.bringUp(Self.did("mail-1"))

    // Then - at once, with no gap
    #expect(await ran("mail-1:send", before + 1))
    #expect(gaps.sleepRequestCount == 0)

    // When - it leaves in a pass, and later something waits in the chat again
    passes.script = { [passes] _, phases in
      if phases == WhistleTransfers.sendPhases { passes.working = [] }
      return .done
    }
    accounts.bringUp(Self.did("mail-1"))
    try await settle()
    passes.script = { _, _ in .done }
    passes.working = ["mail-1"]
    let left = count("mail-1:send")
    accounts.bringUp(Self.did("mail-1"))

    // Then - it takes a turn
    #expect(await gaps.waitForSleepers(1))
    try await settle()
    #expect(count("mail-1:send") == left)
  }

  @Test("should hold the first turn until the main account's upload is over")
  func mainUploadFirst() async throws {
    // Given
    mainSending.withLock { $0 = true }
    accounts.up(Self.did("mail-1"))
    passes.working = ["mail-1"]

    // When
    driver.kick(conversationId: "mail-1", for: .queued)
    #expect(await clock.waitForSleepers(1))

    // Then - not even the gap runs yet
    #expect(gaps.sleeperCount == 0)
    mainSending.withLock { $0 = false }
    clock.advance(by: .seconds(1))
    await passGap()
    #expect(await ran("mail-1:send"))
  }

  @Test("should run a send by hand at once, and again once the link it woke is up")
  func byHandAtOnce() async throws {
    // Given - mail-1 at Maximum, its link down
    passes.working = ["mail-1"]

    // When
    driver.kick(conversationId: "mail-1", for: .sentByHand)

    // Then - prepared and sent with no turn and no gap
    #expect(await ran("mail-1:prepare"))
    #expect(await ran("mail-1:send"))
    #expect(await dialled(1).contains(Self.did("mail-1")))
    #expect(gaps.sleepRequestCount == 0)
    try await settle()
    let before = count("mail-1:send")

    accounts.bringUp(Self.did("mail-1"))

    #expect(await ran("mail-1:send", before + 1))
  }

  @Test("should run a tapped download at once, a held chat's too")
  func tappedAtOnce() async throws {
    accounts.up(Self.did("whistle-1"))
    passes.working = ["whistle-1"]

    driver.kick(conversationId: "whistle-1", for: .tappedDownload)

    #expect(await ran("whistle-1:download"))
    #expect(sends.isEmpty)
    #expect(gaps.sleepRequestCount == 0)
  }

  @Test("should drop the turns when the app leaves, and take them again when it returns")
  func backgroundDropsTurns() async throws {
    accounts.up(Self.did("mail-1"))
    passes.working = ["mail-1"]
    driver.kick(conversationId: "mail-1", for: .queued)
    #expect(await gaps.waitForSleepers(1))

    visibility.background()
    #expect(await waitUntil { passes.cancelled.contains(nil) })
    gaps.advance(by: .seconds(120))
    try await settle()
    #expect(sends.isEmpty)

    visibility.foreground()

    await passGap()
    #expect(await ran("mail-1:send"))
  }

  // MARK: Loops

  @Test("should run the passes of two chats side by side, the second not held by the first")
  func chatsSideBySide() async throws {
    maximum.withLock { $0 = false }
    let gates = holdSends()
    passes.working = Set(Self.mailboxes)

    for chat in Self.mailboxes { driver.kick(conversationId: chat, for: .queued) }

    #expect(await ran("mail-2:send"))
    #expect(await ran("mail-1:download"))
    gates["mail-1"]?.open()
    gates["mail-2"]?.open()
    #expect(await waitUntil { passes.finished.contains("mail-1:send") })
  }

  @Test("should run at most one pass of a loop at a time, and go over the queue once more")
  func oneAtATime() async throws {
    maximum.withLock { $0 = false }
    let held = TestGate()
    let started = TestGate()
    passes.working = ["mail-1"]
    passes.script = { _, phases in
      if phases == WhistleTransfers.sendPhases {
        started.open()
        try await held.wait()
      }
      return .done
    }
    driver.kick(conversationId: "mail-1", for: .queued)
    try await started.wait()

    for _ in 0..<5 { driver.kick(conversationId: "mail-1", for: .queued) }
    try await settle()
    #expect(count("mail-1:send") == 1)
    #expect(passes.mostRunningAtOnce(of: "mail-1:send") == 1)
    held.open()

    #expect(await ran("mail-1:send", 2))
    try await settle()
    #expect(count("mail-1:send") == 2)
  }

  @Test("should hold no more tasks after many kicks than after the first")
  func tasksStayBounded() async throws {
    maximum.withLock { $0 = false }
    passes.working = ["mail-1"]
    accounts.up(Self.did("mail-1"))
    driver.kick(conversationId: "mail-1", for: .queued)
    #expect(await ran("mail-1:send"))
    try await settle()
    let held = driver.heldTasks

    for _ in 2...30 {
      driver.kick(conversationId: "mail-1", for: .queued)
      driver.kick(conversationId: "mail-1", for: .sentByHand)
    }

    #expect(await waitUntil { driver.heldTasks == held })
  }

  @Test("should wake no chat that has no work")
  func noWork() async throws {
    driver.resume()
    #expect(await waitUntil { passes.listed >= 1 })
    try await settle()

    #expect(passes.runs.isEmpty)
  }

  @Test("should run nothing while the app is in the background, and the passes when it returns")
  func foregroundOnly() async throws {
    maximum.withLock { $0 = false }
    visibility.background()
    passes.working = ["mail-1"]

    driver.resume()
    #expect(await waitUntil { passes.listed >= 1 })
    try await settle()
    #expect(passes.runs.isEmpty)

    visibility.foreground()

    #expect(await ran("mail-1:prepare"))
    #expect(await ran("mail-1:send"))
    #expect(await ran("mail-1:download"))
  }

  @Test("should pause the passes in flight when the app leaves the foreground")
  func backgroundCancels() async throws {
    driver.resume()
    #expect(await waitUntil { passes.listed >= 1 })

    visibility.background()

    #expect(await waitUntil { passes.cancelled == [nil] })
  }

  /// A chat below Maximum whose send pass asks for a retry the first time, woken by its link.
  private func retrying(afterMs: Int64) async {
    maximum.withLock { $0 = false }
    let first = OSAllocatedUnfairLock(initialState: true)
    passes.script = { _, phases in
      guard phases == WhistleTransfers.sendPhases,
        first.withLock({
          let was = $0
          $0 = false
          return was
        })
      else { return .done }
      return .retry(afterMs: afterMs)
    }
    driver.resume()
    #expect(await waitUntil { passes.listed >= 1 })
    passes.working = ["mail-1"]
    accounts.bringUp(Self.did("mail-1"))
    #expect(await ran("mail-1:send"))
  }

  @Test("should not run a retry before Tor is ready, and run it as soon as it is")
  func retryWaitsForTor() async throws {
    tor.set(.bootstrapping(percent: 10))
    await retrying(afterMs: 10_000)
    #expect(await clock.waitForSleepers(1))

    clock.advance(by: .seconds(10))
    try await settle()
    #expect(count("mail-1:send") == 1)

    tor.set(.ready)

    #expect(await ran("mail-1:send", 2))
  }

  @Test(
    "should wait a retry between 5 and 300 seconds, whatever the pass asked",
    arguments: [(1, 5), (60_000, 60), (900_000, 300)])
  func retryWaitIsClamped(afterMs: Int64, seconds: Int) async throws {
    await retrying(afterMs: afterMs)
    #expect(await clock.waitForSleepers(1))

    clock.advance(by: .seconds(seconds - 1))
    try await settle()
    #expect(count("mail-1:send") == 1)

    clock.advance(by: .seconds(1))

    #expect(await ran("mail-1:send", 2))
  }

  @Test("should hold the lane at the app lock and run it again after the PIN")
  func stopAndResume() async throws {
    maximum.withLock { $0 = false }
    passes.working = ["mail-1"]
    driver.resume()
    #expect(await ran("mail-1:send"))

    driver.stop()
    #expect(passes.cancelled == [nil])
    try await settle()
    let before = passes.runs.count
    driver.kick(conversationId: "mail-1", for: .sentByHand)
    visibility.foreground()
    try await settle()
    #expect(passes.runs.count == before)

    let sent = count("mail-1:send")
    driver.resume()

    #expect(await ran("mail-1:send", sent + 1))
  }

  @Test("should run no pass without a usable session")
  func noSession() async throws {
    session.usable = false
    passes.working = ["mail-1"]

    driver.resume()
    driver.kick(conversationId: "mail-1", for: .queued)
    try await settle()

    #expect(passes.runs.isEmpty)
    #expect(passes.listed == 0)
  }

  @Test("should stop the pass on one message when that message is cancelled")
  func cancelsOneMessage() async throws {
    driver.resume()
    #expect(await waitUntil { passes.listed >= 1 })

    driver.cancelRunning(messageId: "message-1")

    #expect(passes.cancelled == ["message-1"])
  }

  @Test("should touch no runner before it has work")
  func untouchedBeforeKick() async throws {
    driver.cancelRunning(messageId: nil)
    driver.stop()

    #expect(passes.cancelled.isEmpty)
    #expect(passes.listed == 0)
  }
}

/// The accounts of the lane's chats and their links: `mail-…` chats have a mailbox, `whistle-…`
/// chats a whistle account. A link is down until the test says otherwise.
final class FakeAccounts: Sendable {
  private struct State {
    var up: Set<String> = []
    var dialled: [String] = []
    var dropped: [String] = []
    var waiting: [String: [(gate: TestGate, up: OSAllocatedUnfairLock<Bool>)]] = [:]
    var authenticated: [AsyncStream<String>.Continuation] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The accounts whose links were asked to come up, in order.
  var dialled: [String] { state.withLock { $0.dialled } }

  /// The accounts whose dial was given up, in order.
  var dropped: [String] { state.withLock { $0.dropped } }

  func drop(_ did: String) {
    state.withLock { $0.dropped.append(did) }
  }

  func thread(_ conversationId: String) -> WhistleThread? {
    WhistleThread(
      whistleDid: "did:\(conversationId)", organisation: "did:org", isOpen: true,
      isMailbox: conversationId.hasPrefix("mail"))
  }

  func authentications() -> AsyncStream<String> {
    let (stream, continuation) = AsyncStream.makeStream(of: String.self)
    state.withLock { $0.authenticated.append(continuation) }
    return stream
  }

  /// The link of `did` is up, with nothing announced.
  func up(_ did: String) {
    let waiting = state.withLock { state in
      state.up.insert(did)
      return state.waiting.removeValue(forKey: did) ?? []
    }
    for wait in waiting {
      wait.up.withLock { $0 = true }
      wait.gate.open()
    }
  }

  /// The link of `did` authenticates.
  func bringUp(_ did: String) {
    up(did)
    for continuation in state.withLock({ $0.authenticated }) { continuation.yield(did) }
  }

  /// The waits for the link of `did` run out.
  func giveUp(_ did: String) {
    for wait in state.withLock({ $0.waiting.removeValue(forKey: did) ?? [] }) { wait.gate.open() }
  }

  func awaitUp(_ did: String) async -> Bool {
    let wait = (gate: TestGate(), up: OSAllocatedUnfairLock(initialState: false))
    let isUp = state.withLock { state in
      state.dialled.append(did)
      if state.up.contains(did) { return true }
      state.waiting[did, default: []].append(wait)
      return false
    }
    if isUp { return true }
    guard (try? await wait.gate.wait()) != nil else { return false }
    return wait.up.withLock { $0 }
  }
}

/// The whistle lane's runner as the loops see it: the chats that have work, a script for what each
/// pass answers, and a record of what ran and what was cancelled.
final class FakePasses: WhistleLanePasses {
  private struct State {
    var working: Set<String> = []
    var idle: Set<String> = []
    var runs: [String] = []
    var finished: [String] = []
    var cancelled: [String?] = []
    var listed = 0
    var running: [String: Int] = [:]
    var most: [String: Int] = [:]
    var script: @Sendable (String, Set<TransferPhase>) async throws -> TransferPassResult = {
      _, _ in
      .done
    }
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var working: Set<String> {
    get { state.withLock { $0.working } }
    set { state.withLock { $0.working = newValue } }
  }

  /// The chats with work that reaches no network yet.
  var idle: Set<String> {
    get { state.withLock { $0.idle } }
    set { state.withLock { $0.idle = newValue } }
  }

  var script: @Sendable (String, Set<TransferPhase>) async throws -> TransferPassResult {
    get { state.withLock { $0.script } }
    set { state.withLock { $0.script = newValue } }
  }

  /// The passes begun, as `<conversation>:prepare`, `:send` or `:download`.
  var runs: [String] { state.withLock { $0.runs } }

  /// The passes that came to an end rather than being cancelled.
  var finished: [String] { state.withLock { $0.finished } }

  var cancelled: [String?] { state.withLock { $0.cancelled } }

  /// How often the chats with work were asked for.
  var listed: Int { state.withLock { $0.listed } }

  func mostRunningAtOnce(of run: String) -> Int { state.withLock { $0.most[run] ?? 0 } }

  func run(
    _ phases: Set<TransferPhase>, conversationId: String?,
    onPhase: @escaping @Sendable (TransferPhase) async throws -> Void
  ) async throws -> TransferPassResult {
    let kind =
      switch phases {
      case WhistleTransfers.preparePhases: "prepare"
      case WhistleTransfers.sendPhases: "send"
      default: "download"
      }
    let label = "\(conversationId ?? ""):\(kind)"
    let script = state.withLock { state in
      state.runs.append(label)
      state.running[label, default: 0] += 1
      state.most[label] = max(state.most[label] ?? 0, state.running[label] ?? 0)
      return state.script
    }
    defer { state.withLock { $0.running[label, default: 1] -= 1 } }
    let result = try await script(conversationId ?? "", phases)
    state.withLock { $0.finished.append(label) }
    return result
  }

  func conversationsWithWork() async throws -> Set<String> {
    state.withLock { state in
      state.listed += 1
      return state.working
    }
  }

  func needsNetwork(conversationId: String) async throws -> Bool {
    state.withLock { !$0.idle.contains(conversationId) }
  }

  func cancelRunning(messageId: String?) {
    state.withLock { $0.cancelled.append(messageId) }
  }
}
