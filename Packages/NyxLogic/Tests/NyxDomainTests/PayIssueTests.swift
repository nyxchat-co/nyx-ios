import Foundation
import Testing

@testable import NyxDomain

struct PayIssuePlannerTests {
  private static let now: Int64 = 1_796_083_200_000 + 10 * 86_400_000  // 2026-12-11
  private static let lateDecember: Int64 = 1_798_156_800_000 + 3_600_000  // 2026-12-25 01:00
  private let dec = PayEpoch(id: "2026-12")!
  private let jan = PayEpoch(id: "2027-01")!

  private func steps(
    now: Int64 = now, window: PayWindow? = nil, batched: Set<PayEpoch> = [],
    pending: Set<PayEpoch> = [], renewal: Bool = false
  ) -> [PayIssueStep] {
    PayIssuePlanner.steps(
      now: now, window: window, batched: batched, pending: pending, renewal: renewal,
      jitter: { $0.upperBound })
  }

  @Test("a first activation asks for the month with no wait")
  func firstActivation() {
    #expect(steps() == [PayIssueStep(epoch: dec, delayMillis: 0)])
  }

  @Test("a renewal of a month that has started is asked for at once")
  func startedMonthAtOnce() {
    #expect(steps(renewal: true) == [PayIssueStep(epoch: dec, delayMillis: 0)])
  }

  @Test("an early renewal waits up to 6 hours, a request already sent does not")
  func earlyRenewalWaits() {
    let now = jan.startMillis - PayEpoch.earlyMillis + 1
    #expect(
      steps(now: now, batched: [dec], renewal: true)
        == [PayIssueStep(epoch: jan, delayMillis: 6 * 3_600_000)])
    #expect(
      steps(now: now, batched: [dec], pending: [jan], renewal: true)
        == [PayIssueStep(epoch: jan, delayMillis: 0)])
  }

  @Test("a month with a batch is not asked for again")
  func batchHeld() {
    #expect(steps(batched: [dec]).isEmpty)
  }

  @Test(
    "the next month is asked for from 7 days before it starts",
    arguments: [(0, false), (1, true)] as [(Int64, Bool)])
  func nextMonth(beforeStart: Int64, asked: Bool) {
    let edge = jan.startMillis - PayEpoch.earlyMillis
    let result = steps(now: edge - 1 + beforeStart, batched: [dec])
    #expect(result.map(\.epoch) == (asked ? [jan] : []))
  }

  @Test("the session's window decides the month and when the next one opens")
  func sessionWindow() {
    let window = PayWindow(epoch: dec, nextFromMillis: Self.lateDecember + 86_400_000)
    #expect(steps(now: Self.lateDecember, window: window, batched: [dec]).isEmpty)
    #expect(
      steps(now: Self.lateDecember + 86_400_000, window: window, batched: [dec]).map(\.epoch)
        == [jan])
  }

  @Test("a window reads the session's texts")
  func windowText() {
    #expect(PayWindow(epoch: "2026-12", nextFrom: "2026-12-25")?.epoch == dec)
    #expect(PayWindow(epoch: "2026-12", nextFrom: "soon") == nil)
  }
}

struct PayIssueReplyTests {
  private func body(_ json: String) -> Data { Data(json.utf8) }

  @Test(
    "reads the issuer's answers by status and error",
    arguments: [
      (403, #"{"error":"not_entitled"}"#, PayIssueReply.notEntitled),
      (425, #"{"error":"too_early"}"#, .tooEarly),
      (409, #"{"error":"already_issued"}"#, .alreadyIssued),
      (400, #"{"error":"bad_request"}"#, .badRequest),
      (429, #"{"error":"rate_limited"}"#, .rateLimited),
      (503, #"{"error":"unavailable"}"#, .unavailable),
      (500, "not json", .unavailable),
      (403, #"{"error":"too_early"}"#, .unavailable),
    ])
  func errors(status: Int, json: String, reply: PayIssueReply) {
    #expect(PayIssueReply(status: status, body: body(json)) == reply)
  }

  @Test("reads the signatures of a 200")
  func issued() {
    #expect(
      PayIssueReply(status: 200, body: body(#"{"response":"AQID"}"#))
        == .issued(Data([1, 2, 3]), paidThrough: nil))
    #expect(PayIssueReply(status: 200, body: body(#"{"response":""}"#)) == .unavailable)
    #expect(PayIssueReply(status: 200, body: body("{}")) == .unavailable)
  }

  @Test(
    "reads the day the credential stops being covered, only when it is a day",
    arguments: [
      (#","paid_through":"2027-01-31""#, "2027-01-31" as String?),
      (#","paid_through":"2027-02-30""#, nil), (#","paid_through":"0000-00-00""#, nil),
      (#","paid_through":"soon""#, nil),
      (#","paid_through":20270131"#, nil), ("", nil),
    ])
  func paidThrough(field: String, day: String?) {
    let reply = PayIssueReply(status: 200, body: body(#"{"response":"AQID"\#(field)}"#))

    #expect(reply == .issued(Data([1, 2, 3]), paidThrough: day))
  }

  @Test(
    "decides what to do with each answer",
    arguments: [
      (PayIssueReply.issued(Data([1]), paidThrough: nil), PayIssueFollowUp.keepTokens),
      (.notEntitled, .lapse),
      (.rateLimited, .retry(afterSeconds: 60)),
      (.alreadyIssued, .forgetRequest),
      (.badRequest, .forgetRequest),
      (.tooEarly, .notYet),
      (.unavailable, .wait),
    ])
  func followUp(reply: PayIssueReply, action: PayIssueFollowUp) {
    #expect(PayIssueFollowUp.of(reply) == action)
  }

  @Test(
    "a held epoch waits 6 to 12 hours",
    arguments: [(Int64(0), Int64(21_600_000)), (Int64(21_600_000), Int64(43_200_000))])
  func notYetDelay(draw: Int64, delay: Int64) {
    #expect(PayIssuePlanner.notYetDelay(jitter: { _ in draw }) == delay)
  }

  @Test("the month is the one of the mediator's clock, whatever this phone's clock says")
  func monthByTheMediatorsClock() {
    let dec = PayEpoch(id: "2026-12")!
    let january = dec.next.startMillis
    let minute = Int64(60_000)
    let window = PayWindow(epoch: dec, nextFromMillis: january - PayEpoch.earlyMillis)
    for (ahead, now, month) in [
      (Int64?.some(0), january, dec.next), (0, january - 1, dec),
      (5 * minute, january + minute, dec), (5 * minute, january + 5 * minute, dec.next),
      (-5 * minute, january - 5 * minute, dec.next), (nil, january, dec),
      (0, dec.next.next.startMillis, dec),
    ] {
      #expect(window.at(now, aheadMillis: ahead).epoch == month, "\(ahead ?? -1) at \(now)")
    }
    #expect(
      window.at(january, aheadMillis: 0).nextFromMillis
        == dec.next.next.startMillis - PayEpoch.earlyMillis)
  }
}
