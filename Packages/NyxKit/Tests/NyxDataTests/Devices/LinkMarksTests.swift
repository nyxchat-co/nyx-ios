import NyxDomain
import Testing

@testable import NyxData

@Suite(.timeLimit(.minutes(1)))
struct LinkMarksTests {
  private let preferences = securePreferences()

  @Test("a device linked before the history came by itself owes itself none, one joined since does")
  func onlyAJoinOwesTheHistory() throws {
    let arrival = PreferenceHistoryArrival(preferences: preferences)
    let marker = PreferenceJoinMarker(preferences: preferences)
    // As a device linked with an earlier version is: no mark at all
    #expect(try !arrival.isOwed())

    try marker.mark(.filed)
    try marker.finish()
    #expect(try arrival.isOwed())

    try arrival.markArrived()
    #expect(try !arrival.isOwed())
  }
}
