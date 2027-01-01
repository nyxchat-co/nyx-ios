import Testing

@testable import NyxDomain

/// A call that is live goes on after either end moved the chat to a new DID: its signals are
/// matched on the DIDs the call started with.
struct CallStateLiveCallTests {
  private static let peer = CallPeer(
    conversationID: "chat-1", ourDid: "did:peer:2.EzOurs", peerDid: "did:peer:2.EzTheirs",
    displayName: "Ana")

  private func state(_ phase: CallPhase, peer: CallPeer? = Self.peer) -> CallState {
    var state = CallState()
    state.phase = phase
    state.peer = peer
    return state
  }

  @Test("a signal of the pair of a live call is accepted")
  func liveCallIsAccepted() {
    let live = state(.active).liveCall(from: "did:peer:2.EzTheirs", to: "did:peer:2.EzOurs")
    #expect(live == Self.peer)
  }

  @Test("a signal to the DID a linked device speaks as is the live call's")
  func aDeviceDidIsAccepted() {
    var linked = Self.peer
    linked.deviceDid = "did:peer:2.EzDevice"
    let live = state(.active, peer: linked)
      .liveCall(from: "did:peer:2.EzTheirs", to: "did:peer:2.EzDevice")
    #expect(live == linked)
  }

  @Test(
    "a signal for no live call is dropped",
    arguments: [
      (CallPhase.idle, "did:peer:2.EzTheirs", "did:peer:2.EzOurs"),
      (.ended, "did:peer:2.EzTheirs", "did:peer:2.EzOurs"),
      (.active, "did:peer:2.EzStranger", "did:peer:2.EzOurs"),
      (.active, "did:peer:2.EzTheirs", "did:peer:2.EzOther"),
    ])
  func otherSignalsAreDropped(phase: CallPhase, from: String, to: String) {
    #expect(state(phase).liveCall(from: from, to: to) == nil)
  }

  @Test("a ring that names no one matches nothing")
  func genericRingMatchesNothing() {
    #expect(
      state(.ringing, peer: nil).liveCall(from: "did:peer:2.EzTheirs", to: "did:peer:2.EzOurs")
        == nil)
  }
}
