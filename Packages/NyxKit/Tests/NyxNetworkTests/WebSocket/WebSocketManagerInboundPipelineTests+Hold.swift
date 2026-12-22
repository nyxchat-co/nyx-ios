import Foundation
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxNetwork

/// The bounded wait of `SocketHoldImpl.holdDown()` for the inbound stage.
extension WebSocketManagerInboundPipelineTests {
  @Test("should return from the hold after the bounded wait when a message does not finish")
  func holdDownIsBounded() async throws {
    // Given - m-1 passed the retire check and is admitting its journal row, which does
    // not finish
    let insertGate = TestGate()
    fixture.journal.answerAdmits { _ in try await insertGate.wait() }
    let (manager, handled) = recordingManager()
    manager.onInboundFrame(frame("f-1", Inbound.message("m-1")))
    try #require(await waitUntil { fixture.journal.admitted.count == 1 })
    let hold = SocketHoldImpl(
      manager: manager, receipts: RecordingDeliveredReceiptQueue(), clock: fixture.clock)

    // When - the hold waits for the stage, and the bound passes
    let held = Task { await hold.holdDown() }
    try await fixture.waitForSleepers(1)
    #expect(!held.isCancelled)
    fixture.clock.advance(by: SocketHoldImpl.inboundIdleWait)
    await held.value

    // Then - the hold returned with m-1 still in the stage, and the socket stays held down
    #expect(handled.events.isEmpty)
    manager.connect()
    try await fixture.waitForLog("Socket held down - not connecting")
    #expect(fixture.connecting.dials == 0)
    insertGate.open()
  }
}
