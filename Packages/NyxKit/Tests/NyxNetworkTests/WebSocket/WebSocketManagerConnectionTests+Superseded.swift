import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The device epoch of the AUTH and the 4001 close of `WebSocketManagerConnectionTest`: the
/// mediator closes a phone whose epoch is below the one it holds for the account, and that phone
/// stops dialling for good.
extension WebSocketManagerConnectionTests {
  /// The body of the AUTH message the latest dial handed to Navia.
  func latestAuthBody() throws -> JSONObject {
    let auth = try #require(fixture.authPacks.last)
    return try #require(try JSONObject(parsing: auth.plaintext).optJSONObject("body"))
  }

  /// Waits for the last line of a 4001 close, after the flag, the stood-down dials and the
  /// disconnection that follows them: the close is settled, so a redial that would come has been
  /// scheduled by now.
  func settledAfterSuperseded() async throws {
    try await fixture.waitForLog("Disconnect was intentional - not scheduling a reconnect")
  }

  @Test("should send the device epoch in AUTH when the install has one")
  func epochInAuth() async throws {
    let manager = fixture.manager(deviceEpoch: FakeDeviceEpoch(epoch: 1_700_000_000_123))

    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.open(socketA)

    #expect(try latestAuthBody().optLong("device_epoch") == 1_700_000_000_123)
  }

  @Test("should leave the device epoch out of AUTH when the install never restored")
  func noEpochInAuth() async throws {
    let manager = fixture.manager(deviceEpoch: FakeDeviceEpoch(epoch: nil))

    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.open(socketA)

    #expect(!(try latestAuthBody().has("device_epoch")))
  }

  @Test("should read the device epoch again for each AUTH")
  func epochReadPerAuth() async throws {
    let epoch = FakeDeviceEpoch(epoch: nil)
    let manager = fixture.manager(deviceEpoch: epoch)
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)
    #expect(!(try latestAuthBody().has("device_epoch")))

    epoch.set(1_700_000_000_999)
    socketA.emit(.failed(reason: "connection reset"))
    try await fixture.waitForReconnectScheduled(1)
    fixture.clock.advance(by: .seconds(2))
    try await fixture.waitForDials(2)
    try await fixture.open(socketB)

    #expect(try latestAuthBody().optLong("device_epoch") == 1_700_000_000_999)
  }

  @Test("should not send an AUTH, and retry, when the device epoch cannot be read")
  func unreadableEpoch() async throws {
    let manager = fixture.manager(deviceEpoch: FakeDeviceEpoch(failing: true))

    manager.connect()
    try await fixture.waitForLog("Error reading the device epoch (ReadFailure)")
    try await fixture.waitForSleepers(1)

    #expect(fixture.connecting.dials == 0)
    #expect(fixture.authPacks.isEmpty)
  }

  @Test("should stop reconnecting for good on a 4001 close and refuse a later connect")
  func supersededClose() async throws {
    let superseded = FakeSuperseded()
    let manager = fixture.manager(supersededState: superseded)
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)

    socketA.emit(.closed(code: 4001, reason: "superseded"))
    try await settledAfterSuperseded()
    fixture.clock.advance(by: .seconds(120))

    #expect(superseded.isSuperseded)
    #expect(!manager.isConnected)
    #expect(fixture.connecting.dials == 1)

    // A push wake, or anything else that asks for a connection, cannot revive it.
    manager.connect()
    try await fixture.waitForLog("Account superseded - not connecting")
    #expect(fixture.connecting.dials == 1)
  }

  @Test("should not dial on foreground or on a network change once superseded")
  func supersededStaysDown() async throws {
    let superseded = FakeSuperseded()
    let manager = fixture.manager(supersededState: superseded)
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)
    socketA.emit(.closed(code: 4001, reason: "superseded"))
    try await settledAfterSuperseded()

    manager.checkLiveness()
    fixture.clock.advance(by: .seconds(120))

    #expect(fixture.connecting.dials == 1)
  }

  @Test("should not connect when the account is superseded already")
  func supersededBeforeConnect() async throws {
    let superseded = FakeSuperseded()
    superseded.markSuperseded()
    let manager = fixture.manager(supersededState: superseded)

    manager.connect()
    try await fixture.waitForLog("Account superseded - not connecting")

    #expect(fixture.connecting.dials == 0)
    #expect(fixture.authPacks.isEmpty)
  }

  @Test("should not dial when a 4001 close lands between connect's check and its dial")
  func supersededBetweenCheckAndDial() async throws {
    // The flag reads false for connect()'s first look and the close sets it right after, as a
    // 4001 on another thread would
    let superseded = FakeSuperseded()
    superseded.onRead { number in if number == 1 { superseded.markSuperseded() } }
    let manager = fixture.manager(supersededState: superseded)

    manager.connect()
    try await fixture.waitForLog("Account superseded - not connecting")

    #expect(superseded.memoryReadsSoFar >= 1)
    #expect(fixture.connecting.dials == 0)
    #expect(fixture.authPacks.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test("should read the superseded flag from the store only while it holds no lock")
  func supersededStoreReadHoldsNoLock() async throws {
    let superseded = FakeSuperseded()
    let manager = fixture.manager(supersededState: superseded)
    // Every read of the flag that may reach the Keychain asks for a lock the dial takes, from a
    // thread of its own: a read made under that lock cannot be answered until it returns
    let blocked = OSAllocatedUnfairLock(initialState: 0)
    superseded.onRead { _ in
      let answered = DispatchSemaphore(value: 0)
      Thread.detachNewThread {
        _ = manager.activeJobCount
        answered.signal()
      }
      if answered.wait(timeout: .now() + .seconds(2)) == .timedOut { blocked.withLock { $0 += 1 } }
    }

    manager.connect()
    try await fixture.waitForDials(1)

    #expect(superseded.readsSoFar >= 1)
    #expect(blocked.withLock { $0 } == 0, "the flag was read from the store under stateLock")
  }

  @Test("should still reconnect after any other close code")
  func otherCloseCodeReconnects() async throws {
    let superseded = FakeSuperseded()
    let manager = fixture.manager(supersededState: superseded)
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)

    socketA.emit(.closed(code: 1006, reason: "connection lost"))
    // The backoff's sleeper and the authenticated connection's prune
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: .milliseconds(1_001))
    try await fixture.waitForDials(2)

    #expect(!superseded.isSuperseded)
  }
}
