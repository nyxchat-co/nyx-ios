import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// What the socket hands on of the mediator's `closed` answer to an AUTH.
extension WebSocketManagerConnectionTests {
  private final class RecordingRefusal: ClosedRefusal {
    private let seen = OSAllocatedUnfairLock(initialState: [(did: String, closing: Data)]())

    var dids: [String] { seen.withLock { $0.map(\.did) } }
    var closings: [Data] { seen.withLock { $0.map(\.closing) } }

    func take(did: String, closing: Data) async {
      seen.withLock { $0.append((did, closing)) }
    }
  }

  @Test("a closed refusal is handed on after our AUTH is sent, and never once it is answered")
  func closedRefusal() async throws {
    let refusals = RecordingRefusal()
    let ackTracker = SpyAckTracker()
    let manager = fixture.manager(ackTracker: ackTracker, closedRefusal: refusals)
    func frame(_ closing: String) -> String {
      #"{"type":"\#(MediatorDirectFrame.typeClosed)","closing":"\#(closing)"}"#
    }
    manager.connect()
    try await fixture.waitForDials(1)

    // Ahead of the AUTH, which waits for the hello, it answers nothing we sent
    socketA.emit(.opened)
    socketA.emit(.text(frame(Base64Url.encode(Data("early".utf8)))))
    socketA.emit(.text(ManagerFixture.helloFrame(challenge: ManagerFixture.challenge)))
    try #require(await waitUntil { socketA.sent.contains(ManagerFixture.packedAuth) })
    socketA.emit(.text(frame(Base64Url.encode(Data("mine".utf8)))))
    try #require(await waitUntil { !refusals.closings.isEmpty })

    #expect(refusals.dids == [ManagerFixture.socketDID])
    #expect(refusals.closings == [Data("mine".utf8)])

    fixture.deliverAuthAck(socketA, authID: ackTracker.registered[0])
    try #require(await waitUntil { manager.isConnected })
    socketA.emit(.text(frame(Base64Url.encode(Data("late".utf8)))))
    // It goes on as any frame does: the early one, the ACK and this one are all that were read
    try #require(await waitUntil { fixture.logCount("RECEIVED MESSAGE") == 3 })

    #expect(refusals.closings == [Data("mine".utf8)])
    manager.disconnect()
  }
}
