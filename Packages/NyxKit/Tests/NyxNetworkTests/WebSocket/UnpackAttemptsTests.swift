import NyxFoundation
import NyxProtocol
import Testing

@testable import NyxNetwork

/// `UnpackAttempts`: the transient unpack failures counted per frame, by a digest of the frame,
/// within a bounded map. The port of nyx-android's `UnpackAttemptsTest`.
@Suite(.timeLimit(.minutes(1)))
struct UnpackAttemptsTests {
  private static let frame =
    #"{"protected":"eyJhbGciOiJFQ0RILUVTIn0","ciphertext":"frame-one"}"#
  private static let otherFrame =
    #"{"protected":"eyJhbGciOiJFQ0RILUVTIn0","ciphertext":"frame-two"}"#

  @Test("should count one when a frame fails for the first time")
  func firstFailure() {
    let attempts = UnpackAttempts()

    #expect(attempts.record(Self.frame) == 1)
  }

  @Test("should count up when the same frame fails again")
  func countsUp() {
    let attempts = UnpackAttempts()

    let counts = (0..<4).map { _ in attempts.record(Self.frame) }

    #expect(counts == [1, 2, 3, 4])
  }

  @Test("should count each frame on its own when distinct frames fail")
  func distinctFrames() {
    let attempts = UnpackAttempts()

    _ = attempts.record(Self.frame)
    _ = attempts.record(Self.frame)

    #expect(attempts.record(Self.otherFrame) == 1)
    #expect(attempts.record(Self.frame) == 3)
    #expect(attempts.record(Self.otherFrame) == 2)
  }

  @Test("should add to one count when every delivery of one stored message fails")
  func everyDeliveryOfOneMessage() {
    // Given - both shapes the mediator delivers a stored message in, each delivery under its own
    // delivery id: a wrapper beside the stored object, and the object carrying the id itself
    let shapes: [(String) -> String] = [
      { deliveryID in #"{"json":\#(Self.frame),"delivery_id":"\#(deliveryID)"}"# },
      { deliveryID in String(Self.frame.dropLast()) + #","delivery_id":"\#(deliveryID)"}"# },
    ]

    for shape in shapes {
      let attempts = UnpackAttempts()
      let deliveries = ["delivery-1", "delivery-2", "delivery-3"].map(shape)

      // When - each delivery is recorded under the key MediatorEnvelope derives from it
      let counts = deliveries.map { attempts.record(MediatorEnvelope.parse($0).redeliveryKey) }

      // Then - three deliveries, one frame, and the count reached 3
      #expect(counts == [1, 2, 3])
      #expect(attempts.size == 1)
    }
  }

  @Test("should count frames rather than failures when size is read")
  func sizeCountsFrames() {
    let attempts = UnpackAttempts()
    #expect(attempts.size == 0)

    for _ in 0..<3 { _ = attempts.record(Self.frame) }
    _ = attempts.record(Self.otherFrame)

    #expect(attempts.size == 2)
  }

  @Test("should evict the frame recorded least recently when a full map takes a new frame")
  func evictsLeastRecent() {
    // Given - the map filled to its bound, the oldest entry first
    let capacity = AppConstants.WebSocket.unpackAttemptsCapacity
    let attempts = UnpackAttempts()
    _ = attempts.record("oldest")
    _ = attempts.record("frequent")
    for index in 0..<(capacity - 2) { _ = attempts.record("filler-\(index)") }
    #expect(attempts.size == capacity)

    // When - the frequent frame fails again, then a new frame arrives
    #expect(attempts.record("frequent") == 2)
    #expect(attempts.record("newcomer") == 1)

    // Then - the map stayed at its bound, the frequent frame kept its count
    #expect(attempts.size == capacity)
    #expect(attempts.record("frequent") == 3)

    // And - the least recently recorded frame made room, so it starts over
    #expect(attempts.record("oldest") == 1)
    #expect(attempts.size == capacity)
  }

  @Test("should evict in the order frames were last recorded when the bound is smaller")
  func evictsInRecordOrder() {
    // Given
    let attempts = UnpackAttempts(capacity: 2)
    _ = attempts.record("a")
    _ = attempts.record("b")
    _ = attempts.record("a")

    // When - a third frame arrives, "b" is the one recorded least recently
    _ = attempts.record("c")

    // Then
    #expect(attempts.size == 2)
    #expect(attempts.record("a") == 3)
    #expect(attempts.record("b") == 1)
  }

  @Test("should keep only a digest when a frame is recorded")
  func keepsOnlyADigest() {
    // Given
    let attempts = UnpackAttempts()
    _ = attempts.record(Self.frame)

    // When - every value the instance holds
    let stored = attempts.storedStrings

    // Then - the frame text is nowhere, and one frame is counted
    #expect(!stored.contains { $0.contains("frame-one") })
    #expect(
      stored.contains { $0.utf8.count == 64 && $0.allSatisfy { "0123456789abcdef".contains($0) } })
    #expect(attempts.size == 1)
  }

  @Test("should count every failure when one frame fails on many threads at once")
  func manyThreads() async {
    // Given
    let attempts = UnpackAttempts()
    let threads = 8
    let perThread = 500

    // When
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<threads {
        group.addTask {
          for _ in 0..<perThread { _ = attempts.record(Self.frame) }
        }
      }
    }

    // Then
    #expect(attempts.record(Self.frame) == threads * perThread + 1)
  }
}
