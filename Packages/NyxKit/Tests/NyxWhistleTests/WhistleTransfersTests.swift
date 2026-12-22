import Foundation
import NyxAttachments
import NyxDomain
import NyxTestSupport
import NyxTor
import Testing
import os

@testable import NyxWhistle

/// The loops that run the whistle lane's transfers: foreground only, a sending and a downloading
/// loop for each account, woken by kicks, foregroundings and link authentications. The port of
/// nyx-android's `WhistleTransfersTest`; the runner is a fake that records each pass.
@Suite(.timeLimit(.minutes(1)))
struct WhistleTransfersTests {
  let passes = FakePasses()
  let session = FakeSessionUsable()
  let visibility = FakeVisibility(visible: true)
  let tor = FakeWhistleTor(status: .ready)
  let clock = TestClock()
  let authentications = AsyncStream<Void>.makeStream()
  let transfers: Box

  /// Keeps the transfers alive: its tasks hold it weakly.
  final class Box: Sendable {
    let value: WhistleTransfers

    init(_ value: WhistleTransfers) { self.value = value }
  }

  init() {
    let passes = passes
    let stream = authentications.stream
    transfers = Box(
      WhistleTransfers(
        runner: { passes }, session: session, visibility: visibility,
        authentications: { stream }, tor: tor, clock: clock))
  }

  var driver: WhistleTransfers { transfers.value }

  static let send = "send"
  static let download = "download"

  /// Waits until `run` has been recorded `count` times.
  func ran(_ run: String, _ count: Int = 1) async -> Bool {
    await waitUntil { passes.runs.filter { $0 == run }.count >= count }
  }

  /// Gives a pass that should not happen time to show itself.
  func settle() async throws {
    try await Task.sleep(for: .milliseconds(60))
  }

  @Test("should run a sending pass and a downloading pass when kicked in the foreground")
  func kicked() async throws {
    passes.working = ["whistle-1"]

    driver.kick()

    #expect(await ran("whistle-1:\(Self.send)"))
    #expect(await ran("whistle-1:\(Self.download)"))
  }

  @Test("should run the passes of two accounts side by side, the second not held by the first")
  func accountsSideBySide() async throws {
    let held = TestGate()
    passes.working = ["whistle-1", "whistle-2"]
    passes.script = { conversation, phases in
      if conversation == "whistle-1", phases == WhistleTransfers.sendPhases {
        try await held.wait()
      }
      return .done
    }

    driver.kick()

    #expect(await ran("whistle-2:\(Self.send)"))
    #expect(await ran("whistle-1:\(Self.download)"))
    held.open()
    #expect(await waitUntil { passes.finished.contains("whistle-1:\(Self.send)") })
  }

  @Test("should run at most one pass of a loop at a time, and go over the queue once more")
  func oneAtATime() async throws {
    let held = TestGate()
    let started = TestGate()
    passes.working = ["whistle-1"]
    passes.script = { _, phases in
      if phases == WhistleTransfers.sendPhases {
        started.open()
        try await held.wait()
      }
      return .done
    }
    driver.kick()
    try await started.wait()

    for _ in 0..<5 { driver.kick() }
    try await settle()
    #expect(passes.runs.filter { $0 == "whistle-1:\(Self.send)" }.count == 1)
    #expect(passes.mostRunningAtOnce(of: "whistle-1:\(Self.send)") == 1)
    held.open()

    #expect(await ran("whistle-1:\(Self.send)", 2))
    try await settle()
    #expect(passes.runs.filter { $0 == "whistle-1:\(Self.send)" }.count == 2)
  }

  @Test("should hold no more tasks after many kicks than after the first")
  func tasksStayBounded() async throws {
    passes.working = ["whistle-1"]
    driver.kick()
    #expect(await ran("whistle-1:\(Self.send)"))
    #expect(await waitUntil { passes.listed >= 1 })
    let held = driver.heldTasks

    for count in 2...30 {
      driver.kick()
      #expect(await waitUntil { passes.listed >= count })
    }

    #expect(driver.heldTasks == held)
  }

  @Test("should wake no conversation that has no work, and make loops for none")
  func noWork() async throws {
    driver.kick()
    #expect(await waitUntil { passes.listed >= 1 })
    try await settle()

    #expect(passes.runs.isEmpty)
  }

  @Test("should run a tapped download while a pass that sends is still in flight")
  func downloadBesideUpload() async throws {
    let held = TestGate()
    passes.working = ["whistle-1"]
    passes.script = { _, phases in
      if phases == WhistleTransfers.sendPhases { try await held.wait() }
      return .done
    }

    driver.kick()

    #expect(await waitUntil { passes.finished.contains("whistle-1:\(Self.download)") })
    #expect(!passes.finished.contains("whistle-1:\(Self.send)"))
    held.open()
  }

  @Test("should run nothing while the app is in the background, and the passes when it returns")
  func foregroundOnly() async throws {
    visibility.background()
    passes.working = ["whistle-1"]

    driver.kick()
    #expect(await waitUntil { passes.listed >= 1 })
    try await settle()
    #expect(passes.runs.isEmpty)

    visibility.foreground()

    #expect(await ran("whistle-1:\(Self.send)"))
    #expect(await ran("whistle-1:\(Self.download)"))
  }

  @Test("should pause the passes in flight when the app leaves the foreground")
  func backgroundCancels() async throws {
    driver.kick()
    #expect(await waitUntil { passes.listed >= 1 })

    visibility.background()

    #expect(await waitUntil { passes.cancelled == [nil] })
  }

  @Test("should run a pass of each loop on the authentication of a whistle link")
  func authenticationWakes() async throws {
    driver.kick()
    #expect(await waitUntil { passes.listed >= 1 })
    passes.working = ["whistle-1"]

    authentications.continuation.yield()

    #expect(await ran("whistle-1:\(Self.send)"))
    #expect(await ran("whistle-1:\(Self.download)"))
  }

  @Test("should not run a retry before Tor is ready, and run it as soon as it is")
  func retryWaitsForTor() async throws {
    passes.working = ["whistle-1"]
    let first = OSAllocatedUnfairLock(initialState: true)
    passes.script = { _, phases in
      guard phases == WhistleTransfers.sendPhases,
        first.withLock({
          let was = $0
          $0 = false
          return was
        })
      else { return .done }
      return .retry(afterMs: 10_000)
    }
    tor.set(.bootstrapping(percent: 10))
    driver.kick()
    #expect(await ran("whistle-1:\(Self.send)"))
    #expect(await clock.waitForSleepers(1))

    clock.advance(by: .seconds(10))
    try await settle()
    #expect(passes.runs.filter { $0 == "whistle-1:\(Self.send)" }.count == 1)

    tor.set(.ready)

    #expect(await ran("whistle-1:\(Self.send)", 2))
  }

  @Test(
    "should wait a retry between 5 and 300 seconds, whatever the pass asked",
    arguments: [(1, 5), (60_000, 60), (900_000, 300)])
  func retryWaitIsClamped(afterMs: Int64, seconds: Int) async throws {
    passes.working = ["whistle-1"]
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
    driver.kick()
    #expect(await clock.waitForSleepers(1))

    clock.advance(by: .seconds(seconds - 1))
    try await settle()
    #expect(passes.runs.filter { $0 == "whistle-1:\(Self.send)" }.count == 1)

    clock.advance(by: .seconds(1))

    #expect(await ran("whistle-1:\(Self.send)", 2))
  }

  @Test("should hold the lane at the app lock and run it again after the PIN")
  func stopAndResume() async throws {
    passes.working = ["whistle-1"]
    driver.kick()
    #expect(await ran("whistle-1:\(Self.send)"))

    driver.stop()
    #expect(passes.cancelled == [nil])
    let before = passes.runs.count
    driver.kick()
    visibility.foreground()
    try await settle()
    #expect(passes.runs.count == before)

    driver.resume()

    #expect(await ran("whistle-1:\(Self.send)", 2))
  }

  @Test("should run no pass without a usable session")
  func noSession() async throws {
    session.usable = false
    passes.working = ["whistle-1"]

    driver.kick()
    try await settle()

    #expect(passes.runs.isEmpty)
    #expect(passes.listed == 0)
  }

  @Test("should stop the pass on one message when that message is cancelled")
  func cancelsOneMessage() async throws {
    driver.kick()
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

/// The whistle lane's runner as the loops see it: the conversations that have work, a script for
/// what each pass answers, and a record of what ran and what was cancelled.
final class FakePasses: WhistleLanePasses {
  private struct State {
    var working: Set<String> = []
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

  var script: @Sendable (String, Set<TransferPhase>) async throws -> TransferPassResult {
    get { state.withLock { $0.script } }
    set { state.withLock { $0.script = newValue } }
  }

  /// The passes begun, as `<conversation>:send` or `<conversation>:download`.
  var runs: [String] { state.withLock { $0.runs } }

  /// The passes that came to an end rather than being cancelled.
  var finished: [String] { state.withLock { $0.finished } }

  var cancelled: [String?] { state.withLock { $0.cancelled } }

  /// How often the conversations with work were asked for.
  var listed: Int { state.withLock { $0.listed } }

  func mostRunningAtOnce(of run: String) -> Int { state.withLock { $0.most[run] ?? 0 } }

  func run(
    _ phases: Set<TransferPhase>, conversationId: String?,
    onPhase: @escaping @Sendable (TransferPhase) async throws -> Void
  ) async throws -> TransferPassResult {
    let label =
      "\(conversationId ?? ""):\(phases == WhistleTransfers.sendPhases ? "send" : "download")"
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

  func cancelRunning(messageId: String?) {
    state.withLock { $0.cancelled.append(messageId) }
  }
}
