import Foundation
import NyxFoundation
import NyxProtocol
import NyxPushCore
import NyxTestSupport
import Testing
import os

@testable import NyxPush

/// The `dismiss` member of the ring registration (`docs/protocols/push.md`, "Registration"): said
/// only at a positively read Standard level, and taken back before a raise. The port of the ring
/// dismiss cases of nyx-android's `PushRegistrarTest`; on iOS the member rides on `apns-voip`.
extension PushRegistrarTests {
  private func ringFrames() -> [SentFrame] {
    control.sent.filter { $0.member("platform") == "apns-voip" }
  }

  private func dismissOf(_ frame: SentFrame) -> Bool? {
    frame.members.has("dismiss") ? frame.members.optBoolean("dismiss") : nil
  }

  /// Registered for messages and rings at Standard: the mediator was told the phone takes a
  /// dismiss.
  private func registeredWithDismiss() async throws -> PushRegistrar {
    direct.withLock { $0 = true }
    try registered()
    let registrar = registrar()
    await registrar.setVoipToken("voip-token")
    try await registrar.syncOnConnection()
    #expect(store.read().dismissHeld)
    control.clearSent()
    return registrar
  }

  @Test(
    "should say it takes a dismiss only beside a ring at a positively read Standard level",
    arguments: [true, false])
  func dismissAtStandardOnly(isDirect: Bool) async throws {
    direct.withLock { $0 = isDirect }
    try registered()

    await registrar().setVoipToken("voip-token")

    let frame = try #require(ringFrames().first)
    #expect(dismissOf(frame) == (isDirect ? true : nil))
    #expect(store.read().dismissHeld == isDirect)
    #expect(control.sent.filter { $0.members.has("dismiss") }.count == (isDirect ? 1 : 0))
  }

  @Test("should register the rings once more when they have not said they take a dismiss")
  func registersToSayIt() async throws {
    try registered()
    let registrar = registrar()
    await registrar.setVoipToken("voip-token")
    control.clearSent()

    direct.withLock { $0 = true }
    try await registrar.syncOnConnection()
    try await registrar.syncOnConnection()

    #expect(ringFrames().map { dismissOf($0) } == [true])
  }

  @Test(
    "should withdraw before a raise, wait for the ACK, and ask again only once the raise is over")
  func withdrawsBeforeRaise() async throws {
    let registrar = try await registeredWithDismiss()
    let answer = TestGate()
    control.pending = answer
    let done = OSAllocatedUnfairLock(initialState: false)

    // The raise is under way: the level is not positively Standard from here
    direct.withLock { $0 = false }
    let withdrawal = Task {
      await registrar.withdrawRingDismiss()
      done.withLock { $0 = true }
    }
    #expect(await waitUntil { control.sent.count == 1 })
    #expect(!done.withLock { $0 })
    #expect(ringFrames().map { dismissOf($0) } == [false])
    control.pending = nil
    answer.open()
    await withdrawal.value
    #expect(!store.read().dismissHeld)

    // and while it is under way a registration asks for none
    control.clearSent()
    control.reconnect()
    try await registrar.syncOnConnection()
    #expect(ringFrames().map { dismissOf($0) } == [nil])

    // and it did not happen after all: the registration says it takes one again
    control.clearSent()
    direct.withLock { $0 = true }
    try await registrar.syncOnConnection()
    #expect(ringFrames().map { dismissOf($0) } == [true])
  }

  @Test(
    "should take the registration off when the mediator refuses the frame or the token",
    arguments: [NackCode.invalid, .forbidden])
  func refusedWithdrawal(code: NackCode) async throws {
    let registrar = try await registeredWithDismiss()
    control.enqueue(.nacked(code: code, retryAfterSeconds: nil))

    direct.withLock { $0 = false }
    await registrar.withdrawRingDismiss()

    #expect(control.sentTypes == [Self.pushRegister, Self.pushUnregister])
    #expect(control.sent.last?.member("platform") == "*")
    #expect(!store.read().dismissHeld)
    #expect(store.read().currentKey == nil)
  }

  @Test("should keep the registration and owe the withdrawal when it could not be made")
  func owedWithdrawal() async throws {
    let failures: [ControlResult] = [
      .nacked(code: .rateLimited, retryAfterSeconds: 60),
      .nacked(code: .unavailable, retryAfterSeconds: 5),
      .nacked(code: .staleSession, retryAfterSeconds: nil), .timedOut, .connectionLost,
    ]
    let registrar = try await registeredWithDismiss()
    for failure in failures {
      control.clearSent()
      control.enqueue(failure)

      direct.withLock { $0 = false }
      await registrar.withdrawRingDismiss()

      #expect(control.sentTypes == [Self.pushRegister], "\(failure)")
      #expect(store.read().dismissHeld, "\(failure)")
      #expect(store.read().registeredDay == Self.day, "\(failure)")
      #expect(store.read().voip?.token == "voip-token", "\(failure)")
    }
  }

  @Test("should withdraw with the token on record and ask APNs for none")
  func withdrawsWithTheTokenOnRecord() async throws {
    _ = try await registeredWithDismiss()
    tokenClient.clearCalls()

    // A process that PushKit has not handed its token again
    direct.withLock { $0 = false }
    await registrar().withdrawRingDismiss()

    let frame = try #require(ringFrames().first)
    #expect(frame.member("token") == "voip-token")
    #expect(dismissOf(frame) == false)
    #expect(tokenClient.calls.isEmpty)
    #expect(!store.read().dismissHeld)
  }

  @Test("should not hold a raise back with no connection, and withdraw on the next one")
  func noConnection() async throws {
    let registrar = try await registeredWithDismiss()
    control.listsPushFeature = false

    direct.withLock { $0 = false }
    await registrar.withdrawRingDismiss()

    #expect(control.sent.isEmpty)
    #expect(store.read().dismissHeld)
    #expect(clock.sleepRequestCount == 0)

    control.listsPushFeature = true
    control.reconnect()
    try await registrar.syncOnConnection()
    #expect(ringFrames().map { dismissOf($0) } == [false])
    #expect(!store.read().dismissHeld)
  }

  @Test("should hold a raise back three seconds at most for a silent socket")
  func silentSocket() async throws {
    let registrar = try await registeredWithDismiss()
    control.pending = TestGate()
    direct.withLock { $0 = false }
    let done = OSAllocatedUnfairLock(initialState: false)

    let withdrawal = Task {
      await registrar.withdrawRingDismiss()
      done.withLock { $0 = true }
    }
    #expect(await waitUntil { control.sent.count == 1 && clock.sleeperCount == 1 })
    #expect(clock.deadlines == [TestClock.Instant(offset: .seconds(3))])
    #expect(!done.withLock { $0 })
    clock.advance(by: .seconds(3))
    await withdrawal.value

    #expect(store.read().dismissHeld)
    #expect(store.read().registeredDay == Self.day)
  }

  @Test("should send nothing at a raise while the mediator was never told of a dismiss")
  func nothingToWithdraw() async throws {
    try registered()
    let registrar = registrar()
    await registrar.setVoipToken("voip-token")
    control.clearSent()

    await registrar.withdrawRingDismiss()

    #expect(control.sent.isEmpty)
  }

  @Test("should forget the dismiss with the registration at Maximum")
  func forgottenAtMaximum() async throws {
    let registrar = try await registeredWithDismiss()

    direct.withLock { $0 = false }
    try await moveLevel(registrar, pushAllowed: false)
    await registrar.waitForLaunchedSyncs()

    #expect(control.sent.last?.member("platform") == "*")
    #expect(!store.read().dismissHeld)
  }
}
