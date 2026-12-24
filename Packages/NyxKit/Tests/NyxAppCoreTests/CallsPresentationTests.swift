import NyxDesignSystem
import NyxDomain
import Testing

@testable import NyxAppCore

/// What the call screen and the call buttons show, from the facts behind them.
struct CallsPresentationTests {
  private static let peer = CallPeer(
    conversationID: "c1", ourDid: "did:ours", peerDid: "did:theirs", displayName: "Alice")

  private static func state(named: Bool) -> CallState {
    var state = CallState()
    state.phase = .active
    state.peer = peer
    state.isNamed = named
    return state
  }

  @Test("the call screen names the contact only while the session is open")
  func titleIsGenericWhileTheSessionIsClosed() {
    #expect(CallScreen.title(Self.state(named: true)) == "Alice")
    #expect(CallScreen.title(Self.state(named: false)) != "Alice")
    var outgoing = Self.state(named: false)
    outgoing.direction = .outgoing
    #expect(CallScreen.title(outgoing) != "Alice")
  }

  @Test("a call in a hidden chat names nobody and shows no picture, open session or not")
  func hiddenChatIsNeverNamed() {
    var state = Self.state(named: true)
    state.peer = CallPeer(
      conversationID: "c1", ourDid: "did:ours", peerDid: "did:theirs", displayName: "Alice",
      picture: .avatar(of: "c1", rev: 1), isHidden: true)
    #expect(CallScreen.title(state) == CallScreen.title(Self.state(named: false)))
    #expect(CallScreen.picture(state) == nil)
    #expect(CallScreen.avatarSeed(state) == "")
  }

  @Test("an unnamed call, as on a locked phone, takes no avatar seed, so the colour names no chat")
  func unnamedCallHasNoAvatarSeed() {
    #expect(CallScreen.avatarSeed(Self.state(named: false)) == "")
    #expect(
      CallScreen.avatarSeed(Self.state(named: true)) == Self.state(named: true).peer?.conversationID
    )
  }

  @Test(
    "the call timer reads minutes and seconds",
    arguments: [(0.0, "00:00"), (9.9, "00:09"), (754, "12:34"), (-3, "00:00")])
  func durationReadsAsMinutesAndSeconds(seconds: Double, text: String) {
    #expect(CallScreen.duration(seconds) == text)
  }

  @Test(
    "a call button follows the facts in order: a mailbox or Tor warns, nothing else changes the level",
    arguments: [
      (true, false, true, false, false, CallAvailability.available),
      (true, true, true, false, false, .ipWarning),
      (true, true, false, false, false, .notOffered),
      (true, true, true, true, false, .busy),
      (true, false, false, false, true, .ipWarning),
      (true, false, false, true, true, .busy),
      (true, false, false, false, false, .notOffered),
      (false, true, true, false, true, .notOffered),
    ])
  func availabilityTable(
    callable: Bool, tor: Bool, offered: Bool, busy: Bool, mailbox: Bool, expected: CallAvailability
  ) {
    #expect(
      CallsService.availability(
        isCallable: callable, tor: tor, offered: offered, busy: busy, mailbox: mailbox) == expected)
  }

  @Test(
    "a call log row shows its outcome as a glyph",
    arguments: [
      (CallOutcome.answered, CallDirection.incoming, NyxIcon.phoneIncoming),
      (.answered, .outgoing, .phoneOutgoing),
      (.inProgress, .incoming, .phoneIncoming),
      (.missed, .incoming, .phoneX),
      (.missed, .outgoing, .phoneOutgoing),
      (.declined, .incoming, .phoneOff),
      (.declined, .outgoing, .phoneOff),
      (.failed, .outgoing, .phoneOutgoing),
      (.failed, .incoming, .phoneX),
      (.cancelled, .outgoing, .phoneOutgoing),
      (.cancelled, .incoming, .phoneX),
      (.busy, .outgoing, .phoneOutgoing),
    ])
  func outcomeGlyph(outcome: CallOutcome, direction: CallDirection, icon: NyxIcon) {
    #expect(NyxIcon.call(outcome: outcome, direction: direction) == icon)
  }
}
