import NyxDomain
import Testing

@testable import NyxAppCore

/// When a call keeps the screen on, and when the screen goes dark against the ear.
struct CallDisplayTests {
  @Test(
    "a picture keeps the screen on, a voice on the earpiece darkens it, and a call that is not up neither",
    arguments: [
      (.active, true, .speaker, CallDisplay(staysOn: true)),
      (.active, true, .earpiece, CallDisplay(staysOn: true)),
      (.offered, true, .speaker, CallDisplay(staysOn: true)),
      (.active, false, .earpiece, CallDisplay(darkensAtTheEar: true)),
      (.offered, false, .earpiece, CallDisplay(darkensAtTheEar: true)),
      (.reconnecting, false, .earpiece, CallDisplay(darkensAtTheEar: true)),
      (.active, false, .speaker, CallDisplay()),
      (.active, false, .bluetooth, CallDisplay()),
      (.active, false, .wired, CallDisplay()),
      (.ringing, false, .earpiece, CallDisplay()),
      (.ended, true, .speaker, CallDisplay()),
      (.ended, false, .earpiece, CallDisplay()),
    ] as [(CallPhase, Bool, CallAudioRoute, CallDisplay)])
  func oneToOne(phase: CallPhase, video: Bool, route: CallAudioRoute, expected: CallDisplay) {
    var call = CallState()
    call.phase = phase
    #expect(CallDisplay(call, showsVideo: video, route: route) == expected)
  }

  @Test(
    "a group call keeps the screen on while anybody shows a picture, until it ends",
    arguments: [
      (.active, true, false, nil, true),
      (.joining, true, false, nil, true),
      (.active, false, true, nil, true),
      (.reconnecting, false, false, "p1", true),
      (.active, false, false, nil, false),
      (.ended, true, true, "p1", false),
    ] as [(GroupCallPhase, Bool, Bool, String?, Bool)])
  func group(phase: GroupCallPhase, ours: Bool, theirs: Bool, sharer: String?, staysOn: Bool) {
    let other = GroupCallParticipant(
      pid: "p1", memberDid: "did:member", name: "", muted: false, camera: theirs, speaking: false)
    let state = GroupCallState(
      phase: phase, participants: [other], controls: GroupCallControls(camera: ours),
      screenSharer: sharer)
    #expect(CallDisplay(state) == CallDisplay(staysOn: staysOn))
  }
}
