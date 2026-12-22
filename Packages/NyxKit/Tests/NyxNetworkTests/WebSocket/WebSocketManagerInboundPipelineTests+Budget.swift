import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The bounds of the inbound pipeline of `WebSocketManagerInboundPipelineTests` (IB10): the socket
/// is read only while the stages hold less than their budget, and a frame over the size limit
/// closes the socket.
extension WebSocketManagerInboundPipelineTests {
  /// A manager with a budget of `frames` and `chars`, its socket A open.
  func budgetedManager(frames: Int, chars: Int) async throws -> WebSocketManager {
    let manager = fixture.manager(inboundLimits: (frames, chars))
    manager.addMessageHandler(id: Inbound.handlerID) { _ in }
    manager.connect()
    try await fixture.waitForDials(1)
    fixture.openWithHello(fixture.socketA)
    // The AUTH is written once the hello has been taken, so the socket is being read
    try #require(await waitUntil { !fixture.socketA.sent.isEmpty }, "no AUTH written")
    return manager
  }

  @Test("the socket stops being read while the pipeline holds its frame limit, and goes on after")
  func pausesAtTheFrameLimit() async throws {
    // Given - the main decode stage held on one frame, with room for three
    let manager = try await budgetedManager(frames: 3, chars: 1_000_000)
    let socket = fixture.socketA
    let gate = try await holdMainDecode(manager)

    // When - two more frames wait behind it
    manager.onInboundFrame("p-2")
    #expect(socket.readPauses.isEmpty)
    manager.onInboundFrame("p-3")

    // Then - reads are held back, and the three frames are what the pipeline holds
    #expect(socket.readPauses == [true])
    #expect(manager.inboundHeld.frames == 3)

    // When - the stage is let go
    gate.open()
    try await waitForIdle(manager)

    // Then - reads go on, and the pipeline holds nothing
    #expect(await waitUntil { socket.readPauses == [true, false] })
    #expect(manager.inboundHeld == (0, 0))
  }

  @Test("the socket stops being read while the pipeline holds its character limit")
  func pausesAtTheCharacterLimit() async throws {
    // Given
    let manager = try await budgetedManager(frames: 100, chars: 20)
    let socket = fixture.socketA
    let gate = try await holdMainDecode(manager)
    #expect(socket.readPauses.isEmpty)

    // When - frames of 12 characters take the pipeline past 20
    manager.onInboundFrame("twelve-chars")

    // Then
    #expect(socket.readPauses == [true])
    #expect(manager.inboundHeld.chars == "p-blocker".utf16.count + 12)
    gate.open()
    try await waitForIdle(manager)
    #expect(await waitUntil { socket.readPauses == [true, false] })
  }

  @Test("a delivery holds its share until its handlers have run, and gives it back after")
  func deliveryReleasesAfterDispatch() async throws {
    // Given - a handler that is held, behind a delivery of one frame
    let manager = fixture.manager(inboundLimits: (10, 1_000_000))
    let handled = Timeline()
    let release = TestGate()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      handled.record(Self.idOf(json))
      try? await release.wait()
    }
    let payload = frame("p-1", Inbound.message("m-1"))
    let wrapped = Inbound.delivery("delivery-1", payload)

    // When
    manager.onInboundFrame(wrapped)
    try await waitForEvents(handled, 1)

    // Then - the frame was decoded, and its share stays with the message the handler runs on
    #expect(manager.inboundHeld.frames == 1)
    #expect(manager.inboundHeld.chars == wrapped.utf16.count)
    release.open()
    try await waitForIdle(manager)
    #expect(manager.inboundHeld == (0, 0))
  }

  @Test("a frame that fails to unpack gives its share back")
  func undecodableReleases() async throws {
    // Given
    let manager = fixture.manager(inboundLimits: (10, 1_000_000))

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-1", "not-didcomm"))
    manager.onInboundFrame("Authentication failed: message is not a valid JWE")
    try await waitForIdle(manager)

    // Then
    #expect(manager.inboundHeld == (0, 0))
  }

  @Test("a frame over 5 MiB closes the socket with 1009 and queues nothing of it")
  func oversizedFrame() async throws {
    // Given
    let manager = try await budgetedManager(frames: 100, chars: Int.max / 2)
    let socket = fixture.socketA
    let limit = AppConstants.WebSocket.maxInboundFrameBytes

    // When - a text of the limit's size is read, and one a byte over it
    socket.emit(.text(String(repeating: "a", count: limit)))
    socket.emit(.text(String(repeating: "a", count: limit + 1)))

    // Then - only the second is refused
    #expect(await waitUntil { socket.closes == [1_009] })
    #expect(socket.closeReasons == ["Frame too big"])
    try await waitForIdle(manager)
    #expect(manager.inboundHeld == (0, 0))
  }

  @Test("a frame is measured in UTF-8: few characters of three bytes each can be over the limit")
  func oversizedByBytes() async throws {
    // Given
    let manager = try await budgetedManager(frames: 100, chars: Int.max / 2)
    let socket = fixture.socketA
    let limit = AppConstants.WebSocket.maxInboundFrameBytes

    // When - a text of 3-byte characters, one byte over the limit in UTF-8
    socket.emit(.text(String(repeating: "\u{20AC}", count: limit / 3 + 1)))

    // Then
    #expect(await waitUntil { socket.closes == [1_009] })
    #expect(manager.inboundHeld == (0, 0))
  }
}
