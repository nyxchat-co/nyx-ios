import Foundation
import NyxTestSupport
import Testing
import os

@testable import NyxDeviceTransfer

/// A source of receives that a test completes by hand: what `NWConnection.receive` is to the
/// reader, which has no way to withdraw one that is pending.
private final class ScriptedReceives: Sendable {
  private let pending = OSAllocatedUnfairLock(initialState: [ConnectionReader.Completion]())
  private let armed = OSAllocatedUnfairLock(initialState: 0)

  /// How many receives were armed in all.
  var armedCount: Int { armed.withLock { $0 } }

  /// How many receives are pending.
  var pendingCount: Int { pending.withLock { $0.count } }

  var receive: ConnectionReader.Receive {
    { [self] completion in
      armed.withLock { $0 += 1 }
      pending.withLock { $0.append(completion) }
    }
  }

  /// Completes the oldest pending receive.
  func deliver(_ bytes: [UInt8]? = nil, ended: Bool = false, failure: ConnectionFailure? = nil) {
    let completion = pending.withLock { $0.isEmpty ? nil : $0.removeFirst() }
    completion?(bytes.map { Data($0) }, ended, failure)
  }
}

@Suite(.timeLimit(.minutes(1)))
struct ConnectionReaderTests {
  private let script = ScriptedReceives()
  private let reader: ConnectionReader

  init() {
    let script = script
    reader = ConnectionReader(receive: script.receive)
  }

  @Test("should arm no receive until something waits")
  func armsOnDemand() async throws {
    #expect(script.armedCount == 0)
    let read = Task { try await reader.read(maximum: 10) }
    try #require(await waitUntil { script.pendingCount == 1 })
    script.deliver([1, 2, 3])
    #expect(try await read.value == Data([1, 2, 3]))
    #expect(script.armedCount == 1)
  }

  @Test("should keep one receive pending however many readers wait")
  func oneReceiveAtATime() async throws {
    let first = Task { try await reader.read(maximum: 1) }
    let second = Task { try await reader.read(maximum: 1) }
    try #require(await waitUntil { script.armedCount >= 1 })
    #expect(script.pendingCount == 1)

    script.deliver([1, 2])

    let both = try await first.value! + second.value!
    #expect(both.sorted() == [1, 2])
    #expect(script.armedCount == 1)  // the buffer served both: no second receive
  }

  @Test("should read exactly the bytes asked for across several chunks")
  func readsExactlyAcrossChunks() async throws {
    let read = Task { try await reader.read(exactly: 5) }
    try #require(await waitUntil { script.pendingCount == 1 })
    script.deliver([1, 2])
    try #require(await waitUntil { script.pendingCount == 1 && script.armedCount == 2 })
    script.deliver([3, 4, 5, 6, 7])
    #expect(try await read.value == [1, 2, 3, 4, 5])
    #expect(try await reader.read(maximum: 10) == Data([6, 7]))
  }

  @Test("should report the end of the stream, and a short read as the peer closing")
  func endOfStream() async throws {
    let read = Task { try await reader.read(exactly: 4) }
    try #require(await waitUntil { script.pendingCount == 1 })
    script.deliver([1], ended: true)
    await #expect(throws: ConnectionFailure.peerClosed) { try await read.value }
    #expect(try await reader.read(maximum: 10) == nil)
  }

  @Test("should read what was buffered before a failure, then report it")
  func failureAfterData() async throws {
    let read = Task { try await reader.read(maximum: 10) }
    try #require(await waitUntil { script.pendingCount == 1 })
    script.deliver([9], failure: .io)
    #expect(try await read.value == Data([9]))
    await #expect(throws: ConnectionFailure.io) { try await reader.read(maximum: 10) }
  }

  @Test("should end a wait with the first failure that is set, and keep it")
  func firstFailureWins() async throws {
    let read = Task { try await reader.read(maximum: 10) }
    try #require(await waitUntil { script.pendingCount == 1 })
    reader.fail(.timedOut)
    reader.fail(.peerClosed)
    await #expect(throws: ConnectionFailure.timedOut) { try await read.value }
    script.deliver(nil, ended: false, failure: .io)
    await #expect(throws: ConnectionFailure.timedOut) { try await reader.read(maximum: 1) }
  }

  @Test("should take nothing when it only waits for activity, and wake on the end")
  func activityTakesNothing() async throws {
    let waiting = Task { await reader.waitForActivity() }
    try #require(await waitUntil { script.pendingCount == 1 })
    script.deliver([7, 8])
    #expect(await waiting.value)
    #expect(try await reader.read(maximum: 10) == Data([7, 8]))
  }

  @Test(
    "should return false from a wait for activity that was cancelled, with the receive left pending"
  )
  func cancelledActivityLeavesTheReceive() async throws {
    let waiting = Task { await reader.waitForActivity() }
    try #require(await waitUntil { script.pendingCount == 1 })
    waiting.cancel()
    #expect(await waiting.value == false)
    #expect(script.pendingCount == 1)
    // the receive the watcher armed brings the bytes of the next reader
    script.deliver([5, 6, 7])
    #expect(try await reader.read(exactly: 3) == [5, 6, 7])
  }

  @Test("should keep the first bytes of the ack frame that a SAS-wait receive took")
  func ackFrameSurvivesTheSasWait() async throws {
    // The watcher of the SAS wait waits for activity, then the decision comes and it stops. The
    // receive it armed is still pending, and the old phone's next reader must not lose what that
    // receive brings: the ack frame, a length of 32 and the tag.
    let ack = frame([UInt8](repeating: 0xAB, count: 32))
    let watcher = Task { await reader.waitForActivity() }
    try #require(await waitUntil { script.pendingCount == 1 })
    watcher.cancel()
    _ = await watcher.value
    script.deliver(Array(ack.prefix(3)))
    let read = Task { try await reader.read(exactly: ack.count) }
    try #require(await waitUntil { script.pendingCount == 1 && script.armedCount == 2 })
    script.deliver(Array(ack.dropFirst(3)))
    #expect(try await read.value == ack)
  }

  @Test("should end a blocked read when the reader fails, as a cancelled connection does")
  func failEndsABlockedRead() async throws {
    let reader = reader
    let script = script
    let blocked = Task { try await onThread { try reader.readBlocking(maximum: 10) } }
    try #require(await waitUntil { script.pendingCount == 1 })
    reader.fail(.peerClosed)
    await #expect(throws: ConnectionFailure.peerClosed) { try await blocked.value }
  }

  @Test("should hand a blocking read the bytes of the next receive")
  func blockingReadGetsBytes() async throws {
    let reader = reader
    let script = script
    let blocked = Task { try await onThread { try reader.readBlocking(maximum: 2) } }
    try #require(await waitUntil { script.pendingCount == 1 })
    script.deliver([1, 2, 3])
    #expect(try await blocked.value == Data([1, 2]))
    #expect(try reader.readBlocking(maximum: 5) == Data([3]))
  }
}
