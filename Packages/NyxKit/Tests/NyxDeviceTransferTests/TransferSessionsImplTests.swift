import NyxDomain
import Testing
import os

@testable import NyxDeviceTransfer

/// The factory that the app wires: what it makes, and what it tells the app when a session starts.
struct TransferSessionsImplTests {
  private final class Starts: Sendable {
    private let sending = OSAllocatedUnfairLock(initialState: [Bool]())

    func record(_ value: Bool) { sending.withLock { $0.append(value) } }

    var all: [Bool] { sending.withLock { $0 } }
  }

  @Test("should make a sender and a receiver, and say which when each starts")
  func makesBothSides() {
    let starts = Starts()
    let sessions = TransferSessionsImpl(onStart: { starts.record($0) })

    let sender = sessions.newSender()
    let receiver = sessions.newReceiver()

    #expect(sender is TransferServer)
    #expect(receiver is TransferClient)
    #expect(sender.state == .idle)
    #expect(receiver.state == .idle)
    #expect(starts.all == [true, false])
  }

  @Test("should make a session of its own each time")
  func eachSessionIsNew() {
    let sessions = TransferSessionsImpl()
    #expect(sessions.newSender() !== sessions.newSender())
    #expect(sessions.newReceiver() !== sessions.newReceiver())
  }

  @Test("should tell the app when a session is over")
  func tellsTheAppWhenOver() {
    let finished = OSAllocatedUnfairLock(initialState: 0)
    let sessions = TransferSessionsImpl(onFinished: { finished.withLock { $0 += 1 } })

    sessions.newReceiver().cancel()

    #expect(finished.withLock { $0 } == 1)
  }
}
