import Foundation
import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The socket hold of the old phone's transfer: `WebSocketManager.setHeldDown` of nyx-android's
/// `WebSocketManagerConnectionTest`, and `SocketHoldImpl`, which sets it.
extension WebSocketManagerConnectionTests {
  @Test("should not dial while the socket is held down, and dial again once released")
  func heldDownDoesNotDial() async throws {
    let manager = fixture.manager()
    manager.setHeldDown(true)

    manager.connect()
    try await fixture.waitForLog("Socket held down - not connecting")
    #expect(fixture.connecting.dials == 0)

    manager.setHeldDown(false)
    manager.connect()
    try await fixture.waitForDials(1)
    #expect(fixture.connecting.dials == 1)
  }

  @Test("should not dial when a hold lands between connect's checks and its dial")
  func holdBetweenCheckAndDial() async throws {
    // The hold is set while connect() is between its look at the flags and the state lock: the
    // read of the superseded flag that connect() makes inside the lock, from memory
    let superseded = FakeSuperseded()
    let manager = fixture.manager(supersededState: superseded)
    superseded.onMemoryRead { number in if number == 1 { manager.setHeldDown(true) } }

    manager.connect()
    try await fixture.waitForLog("Socket held down - not connecting")

    #expect(superseded.readsSoFar == 1)
    #expect(superseded.memoryReadsSoFar >= 1)
    #expect(fixture.connecting.dials == 0)
    #expect(fixture.authPacks.isEmpty)
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test("should close the socket and keep it closed while a hold is set")
  func holdDownClosesAndStaysDown() async throws {
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    let hold = SocketHoldImpl(
      manager: manager, receipts: RecordingDeliveredReceiptQueue(), clock: fixture.clock)

    await hold.holdDown()
    #expect(socketA.closes == [1000])
    manager.connect()
    try await fixture.waitForLog("Socket held down - not connecting")
    fixture.clock.advance(by: .seconds(60))
    #expect(fixture.connecting.dials == 1)
  }

  @Test("should send the receipts owed while the socket is still up, then close it")
  func holdDownFlushesBeforeClosing() async throws {
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    let receipts = RecordingDeliveredReceiptQueue()
    let socket = socketA
    let closedWhenFlushed = OSAllocatedUnfairLock(initialState: [Bool]())
    receipts.onFlush { closedWhenFlushed.withLock { $0.append(!socket.closes.isEmpty) } }
    let hold = SocketHoldImpl(manager: manager, receipts: receipts, clock: fixture.clock)

    await hold.holdDown()

    #expect(closedWhenFlushed.withLock { $0 } == [false])
    #expect(socketA.closes == [1000])
  }

  @Test("should close the socket although the caller is cancelled while the receipts go out")
  func holdDownClosesWhenTheFlushIsCancelled() async throws {
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    let receipts = RecordingDeliveredReceiptQueue()
    receipts.onFlush { throw CancellationError() }
    let hold = SocketHoldImpl(manager: manager, receipts: receipts, clock: fixture.clock)

    await hold.holdDown()

    #expect(receipts.flushCount == 1)
    #expect(socketA.closes == [1000])
  }

  @Test("should dial again on a release that reconnects")
  func releaseReconnects() async throws {
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    let hold = SocketHoldImpl(
      manager: manager, receipts: RecordingDeliveredReceiptQueue(), clock: fixture.clock)
    await hold.holdDown()

    hold.release(reconnect: true)

    try await fixture.waitForDials(2)
  }

  @Test("should stay down on a release that does not reconnect, until the next connect")
  func releaseWithoutReconnect() async throws {
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    let hold = SocketHoldImpl(
      manager: manager, receipts: RecordingDeliveredReceiptQueue(), clock: fixture.clock)
    await hold.holdDown()

    hold.release(reconnect: false)
    fixture.clock.advance(by: .seconds(60))
    #expect(fixture.connecting.dials == 1)

    manager.connect()
    try await fixture.waitForDials(2)
  }
}
