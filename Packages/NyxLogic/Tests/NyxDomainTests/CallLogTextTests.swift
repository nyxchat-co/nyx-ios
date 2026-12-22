import NyxL10n
import Testing

@testable import NyxDomain

/// What the call log says of a call, as Signal does: no "Failed" and no "Cancelled".
struct CallLogTextTests {
  private static let table: [(CallOutcome, CallDirection, L10nKey)] = [
    (.failed, .outgoing, .callLogUnanswered),
    (.cancelled, .outgoing, .callLogUnanswered),
    (.failed, .incoming, .callLogMissed),
    (.cancelled, .incoming, .callLogMissed),
    (.missed, .incoming, .callLogMissed),
    (.missed, .outgoing, .callLogUnanswered),
    (.declined, .outgoing, .callLogDeclined),
    (.busy, .outgoing, .callLogBusy),
    (.answered, .outgoing, .callLogOutgoing),
    (.answered, .incoming, .callLogIncoming),
    (.inProgress, .outgoing, .callLogOutgoing),
  ]

  @Test("should map an outcome and a direction to the log's text", arguments: table)
  func logKey(outcome: CallOutcome, direction: CallDirection, key: L10nKey) {
    #expect(outcome.logKey(direction: direction) == key)
  }
}
