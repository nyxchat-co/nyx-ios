import NyxFoundation
import Testing

@testable import NyxProtocol

/// The port of nyx-android's `InboundReceivedAtTest`: the mediator's received time, the clamp that
/// turns it into a message's timestamp, and `MediatorClockOffset`, which moves it onto the device
/// clock.
struct InboundReceivedAtTests {
  private static let minute: Int64 = 60_000

  private func document(_ receivedAt: Int64) -> JSONObject {
    var document = JSONObject()
    document.put("received_at", receivedAt)
    return document
  }

  @Test("an integer in range is a time")
  func integerInRange() {
    #expect(InboundReceivedAt.parse(.integer(1_700_000_000_000)) == 1_700_000_000_000)
    // An Int32 is at most 2^31 milliseconds, which is January 1970: before the app existed
    #expect(InboundReceivedAt.parse(.integer(2_000_000_000)) == nil)
  }

  @Test("the bounds of the range are 2020-01-01 and 2100-01-01, both included")
  func bounds() {
    #expect(InboundReceivedAt.parse(.integer(1_577_836_800_000)) == 1_577_836_800_000)
    #expect(InboundReceivedAt.parse(.integer(1_577_836_799_999)) == nil)
    #expect(InboundReceivedAt.parse(.integer(4_102_444_800_000)) == 4_102_444_800_000)
    #expect(InboundReceivedAt.parse(.integer(4_102_444_800_001)) == nil)
  }

  @Test("anything else is no time")
  func anythingElse() {
    let values: [JSONValue?] = [
      nil, .string("1700000000000"), .double(1.7e12), .integer(0), .integer(-1), .integer(1_000),
      .integer(5_000_000_000_000), .bool(true), .null,
    ]
    for value in values {
      #expect(InboundReceivedAt.parse(value) == nil, "\(String(describing: value))")
    }
  }

  @Test("a time ahead of now is held to now, and none at all is now")
  func timestampOf() {
    let now: Int64 = 1_700_000_100_000
    var soon = JSONObject()
    soon.put("received_at", "soon")

    #expect(
      InboundReceivedAt.timestampOf(document(1_700_000_000_000), now: now) == 1_700_000_000_000)
    #expect(InboundReceivedAt.timestampOf(document(1_700_000_900_000), now: now) == now)
    #expect(InboundReceivedAt.timestampOf(JSONObject(), now: now) == now)
    #expect(InboundReceivedAt.timestampOf(soon, now: now) == now)
  }

  private func document(_ receivedAt: Int64, sentAt: Int64) -> JSONObject {
    var document = document(receivedAt)
    document.put("sent_at", sentAt)
    return document
  }

  @Test(
    "a resend of history is stamped with the time it was written, never later than the mediator's")
  func resendIsStampedWithTheTimeItWasWritten() {
    let now: Int64 = 1_700_000_100_000
    let received: Int64 = 1_700_000_000_000

    #expect(
      InboundReceivedAt.timestampOf(
        document(received, sentAt: 1_699_999_000_000), now: now) == 1_699_999_000_000)
    // A time ahead of the mediator's is held to it, so a peer cannot put a message in the future
    #expect(
      InboundReceivedAt.timestampOf(document(received, sentAt: received + 5_000), now: now)
        == received)
    // With no mediator time, the time of now does the same
    var bare = JSONObject()
    bare.put("sent_at", 1_699_999_000_000 as Int64)
    #expect(InboundReceivedAt.timestampOf(bare, now: now) == 1_699_999_000_000)
  }

  @Test("a time the sender names is held to the window a resend reaches, and a non-time is ignored")
  func sentAtIsHeldToTheResendWindow() throws {
    let now: Int64 = 1_700_000_100_000
    let received: Int64 = 1_700_000_000_000
    let window = AppConstants.Ratchet.resendMaxAge.wholeMilliseconds

    #expect(
      InboundReceivedAt.timestampOf(document(received, sentAt: 1_600_000_000_000), now: now)
        == received - window)
    let notTimes: [JSONValue] = [
      .string("yesterday"), .double(1.69e12), .integer(0), .integer(-1),
      .integer(5_000_000_000_000), .bool(true), .null,
    ]
    for value in notTimes {
      var message = document(received)
      try message.put("sent_at", value)
      #expect(
        InboundReceivedAt.timestampOf(message, now: now) == received, "\(value)")
    }
  }

  @Test("the field of the sent time is sent_at")
  func sentAtField() {
    #expect(InboundReceivedAt.fieldSentAt == "sent_at")
  }

  // MARK: - The clock offset

  @Test(
    "an auto reply a second after the open sorts after it when the device runs two minutes ahead")
  func replySortsAfterOpen() {
    // The mediator took the open at t0; this device's clock is 2 minutes ahead and the frame took
    // 50 ms
    let t0: Int64 = 1_700_000_000_000
    let ahead = 2 * Self.minute
    let offset = MediatorClockOffset()
    offset.seed(serverTime: t0, now: t0 + ahead + 80)

    let openArrives = t0 + ahead + 50
    let openStamp = offset.adjust(t0, now: openArrives)
    let replyArrives = t0 + 1_000 + ahead + 50
    let replyStamp = offset.adjust(t0 + 1_000, now: replyArrives)

    #expect(openStamp == openArrives)
    #expect(replyStamp == openStamp + 1_000)
  }

  @Test("a queue of old frames keeps its sent times when the upgrade reply seeded the offset")
  func seededQueue() {
    let offset = MediatorClockOffset()
    let now: Int64 = 1_700_000_000_000
    let hourAgo = now - 3_600_000

    offset.seed(serverTime: now - 2_000, now: now)  // the device runs 2 s ahead

    // Both frames waited an hour in the mediator's queue
    #expect(offset.adjust(hourAgo, now: now) == hourAgo + 2_000)
    #expect(offset.adjust(hourAgo + 60_000, now: now) == hourAgo + 60_000 + 2_000)
  }

  @Test("a delayed frame does not lift the offset, and a new connection starts afresh")
  func delayedFrameAndNewConnection() {
    let offset = MediatorClockOffset()
    let sent: Int64 = 1_700_000_000_000

    offset.seed(serverTime: sent, now: sent + 100)

    // A frame that sat in the queue for an hour is stamped with when it was sent
    #expect(offset.adjust(sent - 3_600_000, now: sent + 100) == sent - 3_600_000 + 100)
    // The next connection has an instance of its own and learns its clock offset again
    let next = MediatorClockOffset()
    next.seed(serverTime: sent, now: sent + 5)
    #expect(next.adjust(sent, now: sent + 5) == sent + 5)
    // The first connection's estimate is untouched
    #expect(offset.adjust(sent, now: sent + 5) == sent + 5)
  }

  @Test("an offset never puts a stamp later than now")
  func neverLaterThanNow() {
    let offset = MediatorClockOffset()
    let sent: Int64 = 1_700_000_000_000

    offset.seed(serverTime: sent, now: sent + 10)

    // The mediator's time runs ahead of anything seen: the stamp is held at now
    #expect(offset.adjust(sent + 900, now: sent + 500) == sent + 500)
  }

  @Test("a queued frame keeps its own time and makes no offset when the connection named no Date")
  func queuedFrameWithoutADate() {
    let offset = MediatorClockOffset()
    let now: Int64 = 1_700_000_000_000

    #expect(offset.adjust(now - 3_600_000, now: now) == now - 3_600_000)
    #expect(offset.adjust(now - 1_800_000, now: now) == now - 1_800_000)
    #expect(offset.adjust(now + 5_000, now: now) == now)
  }

  @Test("a second seed only lowers the estimate")
  func seedOnlyLowers() {
    let offset = MediatorClockOffset()
    let now: Int64 = 1_700_000_000_000

    offset.seed(serverTime: now - 100, now: now)  // estimate 100
    offset.seed(serverTime: now - 5_000, now: now)  // 5000: not lower, ignored

    #expect(offset.adjust(now - 100, now: now) == now)
  }
}
