import Foundation
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// `MediatorAuthenticator` and `ReconnectBackoff`: the AUTH of every dial attempt and its ACK
/// within 30 s, and the waits between attempts, as nyx-android's `WebSocketManager` builds, writes
/// and times them (`performConnection`, `authenticate`, `calculateReconnectDelay`).
@Suite(.timeLimit(.minutes(1)))
struct MediatorAuthenticatorTests {
  static let socketDID = "did:peer:2.EzSocketDid"
  static let mediatorDID = "did:peer:2.EzMediatorDid"

  let packer = FakeFramePacker()
  let lock = FakeLockDeadlineCheck()
  let didReads = OSAllocatedUnfairLock(initialState: 0)
  let currentDID = OSAllocatedUnfairLock<String?>(
    initialState: MediatorAuthenticatorTests.socketDID)
  let clock = TestClock()
  let sink = RecordingLogSink()
  let authenticator: MediatorAuthenticator

  static let challenge = "yB3_hQ0xk-2pLm9Wq7TzAg"
  static let build: Int64 = 42

  let epoch = OSAllocatedUnfairLock<Int64?>(initialState: nil)

  init() {
    authenticator = MediatorAuthenticator(
      packer: packer,
      lockDeadlineCheck: lock,
      socketDID: { [didReads, currentDID] in
        didReads.withLock { $0 += 1 }
        return currentDID.withLock { $0 }
      },
      deviceEpoch: { [epoch] in epoch.withLock { $0 } },
      mediatorDID: Self.mediatorDID,
      build: Self.build,
      clock: clock,
      newID: WireLimits.newID,
      log: sink.log(.websocket)
    )
  }

  private func ready() async throws -> MediatorAuthenticator.AuthPlan {
    guard case .ready(let plan) = try await authenticator.prepare() else {
      Issue.record("no AUTH planned")
      throw CancellationError()
    }
    return plan
  }

  // MARK: - prepare

  @Test("the plan names the socket DID and a fresh UUID, and packs nothing before the hello")
  func plan() async throws {
    let plan = try await ready()

    #expect(plan.did == Self.socketDID)
    #expect(UUID(uuidString: plan.id) != nil)
    #expect(plan.deviceEpoch == nil)
    // The AUTH echoes the hello's challenge, which no plan knows yet
    #expect(packer.calls.isEmpty)
  }

  @Test("the plan carries the device epoch only when the install has one")
  func planEpoch() async throws {
    epoch.withLock { $0 = 1_700_000_000_123 }

    #expect(try await ready().deviceEpoch == 1_700_000_000_123)
  }

  @Test("an epoch that cannot be read is retried, never an AUTH without it")
  func unreadableEpoch() async throws {
    let failing = MediatorAuthenticator(
      packer: packer, lockDeadlineCheck: lock, socketDID: { Self.socketDID },
      deviceEpoch: { throw QuotingError(text: "preferences held \(Self.socketDID)") },
      mediatorDID: Self.mediatorDID, build: Self.build, clock: clock,
      newID: WireLimits.newID, log: sink.log(.websocket))

    #expect(try await failing.prepare() == .retry)
    #expect(sink.messages.contains("Error reading the device epoch (QuotingError)"))
    #expect(!sink.messages.contains { $0.contains(Self.socketDID) })
  }

  @Test("every attempt gets a fresh id")
  func freshID() async throws {
    let first = try await ready()
    let second = try await ready()

    #expect(first.id != second.id)
  }

  @Test("once the lock deadline has passed the dial is abandoned before the DID is read")
  func abandoned() async throws {
    lock.closing = true

    #expect(try await authenticator.prepare() == .abandoned)
    #expect(didReads.withLock { $0 } == 0)
    #expect(packer.calls.isEmpty)
    #expect(sink.messages == ["Session locked - dial abandoned"])
  }

  @Test("no socket DID, or an empty one, is retried, with nothing packed")
  func noSocketDID() async throws {
    currentDID.withLock { $0 = nil }
    #expect(try await authenticator.prepare() == .retry)
    currentDID.withLock { $0 = "" }
    #expect(try await authenticator.prepare() == .retry)

    #expect(packer.calls.isEmpty)
    #expect(sink.messages.contains("Failed to get DID for mediator - will retry"))
  }

  @Test("the plan's description and mirror name neither its id nor its DID")
  func planDescription() async throws {
    let plan = MediatorAuthenticator.AuthPlan(
      id: "auth-id-1", did: "did:peer:2.EzPlanDid", deviceEpoch: 7)
    var dumped = ""
    dump(plan, to: &dumped)

    for text in [String(describing: plan), String(reflecting: plan), dumped] {
      #expect(!text.contains("auth-id-1"))
      #expect(!text.contains("EzPlanDid"))
    }
  }

  // MARK: - authenticate

  private let plan = MediatorAuthenticator.AuthPlan(
    id: "auth-1", did: MediatorAuthenticatorTests.socketDID, deviceEpoch: nil)

  /// Runs `authenticate` for `plan`, given `hello` as the mediator's hello of this socket.
  private func started(
    on socket: FakeWebSocketTransport,
    hello: AsyncOneShot<String>,
    acks: FakeAckWaiting,
    plan: MediatorAuthenticator.AuthPlan? = nil,
    isCurrent: @escaping @Sendable () -> Bool = { true }
  ) -> Task<AckResult, any Error> {
    let plan = plan ?? self.plan
    return Task { [authenticator] in
      try await authenticator.authenticate(
        plan, on: socket, hello: hello, acks: acks, isCurrent: isCurrent)
    }
  }

  /// Waits for the AUTH's ACK wait to start: the hello's wait has ended and its timer is gone.
  private func untilWaitingForAck(_ acks: FakeAckWaiting) async throws {
    try #require(await waitUntil { acks.registered.contains("auth-1") })
  }

  @Test("the AUTH echoes the hello's challenge and names this client, packed opening Navia")
  func authEchoesTheChallenge() async throws {
    let socket = FakeWebSocketTransport()
    let acks = FakeAckWaiting()
    let hello = AsyncOneShot<String>()

    let auth = started(on: socket, hello: hello, acks: acks)
    try #require(await clock.waitForSleepers(1))
    #expect(packer.calls.isEmpty, "the AUTH was packed before the hello")
    hello.complete(Self.challenge)
    try await untilWaitingForAck(acks)
    acks.complete("auth-1")

    #expect(try await auth.value == .acked)
    let call = try #require(packer.calls.first)
    #expect(packer.calls.count == 1)
    #expect(call.openNavia)
    #expect(call.from == Self.socketDID)
    #expect(call.to == Self.mediatorDID)
    #expect(
      call.plaintext
        == MediatorPlaintext.connectionAuth(
          id: "auth-1", from: Self.socketDID, mediatorDID: Self.mediatorDID,
          challenge: Self.challenge, platform: "ios", build: Self.build))
    #expect(socket.sent == [FakeFramePacker.packed])
    #expect(sink.messages.contains("WebSocket authenticated"))
  }

  @Test("the AUTH of a plan with a device epoch carries it")
  func authCarriesTheEpoch() async throws {
    let socket = FakeWebSocketTransport()
    let acks = FakeAckWaiting()
    let hello = AsyncOneShot<String>()
    hello.complete(Self.challenge)
    let withEpoch = MediatorAuthenticator.AuthPlan(
      id: "auth-1", did: Self.socketDID, deviceEpoch: 1_700_000_000_123)

    let auth = started(on: socket, hello: hello, acks: acks, plan: withEpoch)
    try await untilWaitingForAck(acks)
    acks.complete("auth-1")

    #expect(try await auth.value == .acked)
    let plaintext = try #require(packer.calls.first).plaintext
    let body = try #require(try JSONObject(parsing: plaintext).optJSONObject("body"))
    #expect(body.optLong("device_epoch") == 1_700_000_000_123)
  }

  @Test("a reconnect packs its own AUTH on its own hello's challenge")
  func reconnectUsesAFreshChallenge() async throws {
    var challenges: [String] = []
    for challenge in ["first-challenge", "second-challenge"] {
      // The tracker of a new connection starts empty
      let acks = FakeAckWaiting()
      let socket = FakeWebSocketTransport()
      let hello = AsyncOneShot<String>()
      hello.complete(challenge)
      let auth = started(on: socket, hello: hello, acks: acks)
      try await untilWaitingForAck(acks)
      acks.complete("auth-1")
      #expect(try await auth.value == .acked)
      let plaintext = try #require(packer.calls.last).plaintext
      let body = try #require(try JSONObject(parsing: plaintext).optJSONObject("body"))
      challenges.append(body.optString("challenge"))
    }

    #expect(challenges == ["first-challenge", "second-challenge"])
  }

  @Test("no hello within the hello timeout times the AUTH out with nothing packed or written")
  func noHello() async throws {
    let socket = FakeWebSocketTransport()
    let acks = FakeAckWaiting()
    let hello = AsyncOneShot<String>()

    let auth = started(on: socket, hello: hello, acks: acks)
    try #require(await clock.waitForSleepers(1))
    clock.advance(by: AppConstants.Mediator.helloTimeout - .milliseconds(1))
    #expect(clock.sleeperCount == 1)
    clock.advance(by: .milliseconds(2))

    #expect(try await auth.value == .timedOut)
    #expect(packer.calls.isEmpty)
    #expect(socket.sent.isEmpty)
    #expect(acks.registered.isEmpty)
    #expect(sink.messages.contains("No hello from the mediator - the connection is dropped"))
  }

  @Test("a connection replaced or locked while it waited for its hello packs no AUTH")
  func staleAfterHello() async throws {
    let socket = FakeWebSocketTransport()
    let acks = FakeAckWaiting()
    let hello = AsyncOneShot<String>()
    hello.complete(Self.challenge)

    let replaced = started(on: socket, hello: hello, acks: acks, isCurrent: { false })
    #expect(try await replaced.value == .notConnected)
    lock.closing = true
    let locked = started(on: socket, hello: hello, acks: acks)
    #expect(try await locked.value == .notConnected)

    #expect(packer.calls.isEmpty)
    #expect(socket.sent.isEmpty)
  }

  @Test("an AUTH that cannot be packed, or finds Navia closed, fails, naming the type only")
  func packFails() async throws {
    let socket = FakeWebSocketTransport()
    let acks = FakeAckWaiting()
    let hello = AsyncOneShot<String>()
    hello.complete(Self.challenge)
    packer.answer { _ in throw QuotingError(text: "pack failed for \(Self.socketDID)") }

    let thrown = started(on: socket, hello: hello, acks: acks)
    #expect(try await thrown.value == .failed(reason: "AUTH could not be packed"))
    packer.answer { _ in .naviaClosed }
    let closed = started(on: socket, hello: hello, acks: acks)
    #expect(try await closed.value == .failed(reason: "AUTH could not be packed"))

    #expect(sink.messages.contains("AUTH could not be packed (QuotingError)"))
    #expect(!sink.messages.contains { $0.contains("pack failed") })
    #expect(socket.sent.isEmpty)
  }

  @Test("the waiter is registered before the write, so an ACK that lands during it still counts")
  func ackDuringWrite() async throws {
    let socket = FakeWebSocketTransport()
    let acks = FakeAckWaiting()
    let hello = AsyncOneShot<String>()
    hello.complete(Self.challenge)
    socket.onSend { [acks] _ in acks.complete("auth-1") }

    let auth = started(on: socket, hello: hello, acks: acks)

    #expect(try await auth.value == .acked)
    #expect(socket.sent == [FakeFramePacker.packed])
    #expect(acks.registered == ["auth-1"])
    #expect(acks.pending.isEmpty)
  }

  @Test("no ACK within 30 s times the AUTH out")
  func timesOut() async throws {
    let socket = FakeWebSocketTransport()
    let acks = FakeAckWaiting()
    let hello = AsyncOneShot<String>()
    hello.complete(Self.challenge)

    let auth = started(on: socket, hello: hello, acks: acks)
    try await untilWaitingForAck(acks)
    try #require(await clock.waitForSleepers(1))
    clock.advance(by: AppConstants.Mediator.authAckTimeout - .milliseconds(1))
    #expect(clock.sleeperCount == 1)
    clock.advance(by: .milliseconds(2))

    #expect(try await auth.value == .timedOut)
    #expect(acks.pending.isEmpty)
    #expect(sink.messages.contains("WebSocket AUTH failed (TimedOut)"))
  }

  @Test("a socket that drops during the wait fails the AUTH with the drop's reason")
  func failed() async throws {
    let socket = FakeWebSocketTransport()
    let acks = FakeAckWaiting()
    let hello = AsyncOneShot<String>()
    hello.complete(Self.challenge)

    let auth = started(on: socket, hello: hello, acks: acks)
    try await untilWaitingForAck(acks)
    acks.complete("auth-1", with: .failed(reason: "Connection lost"))

    #expect(try await auth.value == .failed(reason: "Connection lost"))
  }

  @Test("a NACK of the AUTH ends the wait with the refusal and its code")
  func nacked() async throws {
    let socket = FakeWebSocketTransport()
    let acks = FakeAckWaiting()
    let hello = AsyncOneShot<String>()
    hello.complete(Self.challenge)

    let auth = started(on: socket, hello: hello, acks: acks)
    try await untilWaitingForAck(acks)
    acks.complete("auth-1", with: .nacked(code: .forbidden, retryAfterSeconds: nil))

    #expect(try await auth.value == .nacked(code: .forbidden, retryAfterSeconds: nil))
    #expect(sink.messages.contains("WebSocket AUTH failed (Nacked)"))
  }

  @Test("a socket that refuses the AUTH is not connected, and nothing waits")
  func refused() async throws {
    let socket = FakeWebSocketTransport()
    socket.accepts(false)
    let acks = FakeAckWaiting()
    let hello = AsyncOneShot<String>()
    hello.complete(Self.challenge)

    let auth = started(on: socket, hello: hello, acks: acks)

    #expect(try await auth.value == .notConnected)
    #expect(acks.pending.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test("an AUTH over the frame budget fails, with nothing written")
  func overBudget() async throws {
    let socket = FakeWebSocketTransport()
    let acks = FakeAckWaiting()
    let hello = AsyncOneShot<String>()
    hello.complete(Self.challenge)
    packer.answer { _ in
      .packed(String(repeating: "a", count: AppConstants.WebSocket.maxFrameBytes + 1))
    }

    let auth = started(on: socket, hello: hello, acks: acks)

    #expect(
      try await auth.value
        == .failed(
          reason: FrameTooLargeError(
            frameBytes: Int64(AppConstants.WebSocket.maxFrameBytes + 1),
            limitBytes: Int64(AppConstants.WebSocket.maxFrameBytes)
          ).message))
    #expect(socket.sent.isEmpty)
    #expect(acks.pending.isEmpty)
  }

  @Test("a cancelled wait throws its cancellation and leaves no waiter")
  func cancelledWait() async throws {
    let socket = FakeWebSocketTransport()
    let acks = FakeAckWaiting()
    let hello = AsyncOneShot<String>()
    hello.complete(Self.challenge)

    let auth = started(on: socket, hello: hello, acks: acks)
    try await untilWaitingForAck(acks)
    auth.cancel()

    await #expect(throws: CancellationError.self) { try await auth.value }
    #expect(acks.pending.isEmpty)
  }

  @Test("a cancelled wait for the hello throws its cancellation")
  func cancelledHelloWait() async throws {
    let socket = FakeWebSocketTransport()
    let acks = FakeAckWaiting()
    let hello = AsyncOneShot<String>()

    let auth = started(on: socket, hello: hello, acks: acks)
    try #require(await clock.waitForSleepers(1))
    auth.cancel()

    await #expect(throws: CancellationError.self) { try await auth.value }
    #expect(packer.calls.isEmpty)
  }

  @Test("the log names no id, DID or challenge")
  func logs() async throws {
    let socket = FakeWebSocketTransport()
    let acks = FakeAckWaiting()
    let hello = AsyncOneShot<String>()
    hello.complete(Self.challenge)
    let auth = started(on: socket, hello: hello, acks: acks)
    try await untilWaitingForAck(acks)
    acks.complete("auth-1")
    _ = try await auth.value

    for line in sink.messages {
      #expect(!line.contains("auth-1"))
      #expect(!line.contains(Self.socketDID))
      #expect(!line.contains(Self.mediatorDID))
      #expect(!line.contains(Self.challenge))
    }
  }

  // MARK: - ReconnectBackoff

  @Test("the waits double from 1 s and stop at 30 s, and a reset starts over")
  func backoff() {
    var backoff = ReconnectBackoff()

    let waits = (0..<8).map { _ in backoff.nextDelay(random: 0.5) }

    #expect(waits == [1, 2, 4, 8, 16, 30, 30, 30].map { Duration.seconds($0) })
    #expect(backoff.attempts == 8)
    backoff.reset()
    #expect(backoff.nextDelay(random: 0.5) == .seconds(1))
  }

  @Test("each wait is spread a quarter either way, the 30 s cap included")
  func backoffJitter() {
    var low = ReconnectBackoff(attempts: 10)
    var high = ReconnectBackoff(attempts: 10)

    #expect(low.nextDelay(random: 0) == .seconds(22.5))
    #expect(high.nextDelay(random: 1) == .seconds(37.5))
  }

  @Test("the attempt count wraps as Kotlin's Int does, and the wait with it")
  func backoffWraps() {
    var backoff = ReconnectBackoff(attempts: .max)

    #expect(backoff.nextDelay(random: 0.5) == .seconds(30))
    #expect(backoff.attempts == .min)
    // Kotlin's 1 shl Int.MIN_VALUE reads the low five bits, 0
    #expect(backoff.nextDelay(random: 0.5) == .seconds(1))
  }
}
