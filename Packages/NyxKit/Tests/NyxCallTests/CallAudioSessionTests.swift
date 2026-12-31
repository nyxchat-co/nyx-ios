import AVFoundation
import CallKit
import LiveKitWebRTC
import Testing

@testable import NyxCall

@Suite(.serialized) struct CallAudioSessionTests {
  init() { CallAudioSession.choose(loudspeaker: false) }

  @Test("libwebrtc configures a call's session for two-way voice, whatever category it was left in")
  func webRtcConfigurationIsTwoWayVoice() throws {
    try AVAudioSession.sharedInstance().setCategory(.soloAmbient, mode: .default)
    WebRtcMediaEngine.prepare()
    // The engine's configuration is built once; each call sets it again
    CallAudioSession.apply(loudspeaker: false)

    let configuration = LKRTCAudioSessionConfiguration.webRTC()
    #expect(configuration.category == AVAudioSession.Category.playAndRecord.rawValue)
    #expect(configuration.mode == AVAudioSession.Mode.voiceChat.rawValue)
    #expect(configuration.categoryOptions.contains(.allowBluetoothHFP))
  }

  /// Activates the session the way CallKit does, after the call's audio had been left solo ambient.
  private func activate(_ system: CallKitSystem) throws -> AVAudioSession {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.soloAmbient, mode: .default)
    system.provider(CXProvider(configuration: CallKitSystem.configuration()), didActivate: session)
    return session
  }

  @Test("CallKit's activation leaves a voice call's session two-way, whatever it was left in")
  func activationSetsTwoWayVoice() throws {
    let session = try activate(CallKitSystem(watchMayBePaired: { true }))

    #expect(session.category == .playAndRecord)
    #expect(session.mode == .voiceChat)
    #expect(session.categoryOptions.contains(.allowBluetoothHFP))
    #expect(!session.categoryOptions.contains(.defaultToSpeaker))
    #expect(LKRTCAudioSessionConfiguration.webRTC().mode == session.mode.rawValue)
  }

  /// libwebrtc sets the session to its own configuration when its audio unit starts; a change there
  /// would restart the voice processing unit without echo cancellation.
  @Test("a call routed to the loudspeaker starts in video chat, and libwebrtc asks for the same")
  func loudspeakerCallStartsOnTheLoudspeaker() throws {
    let system = CallKitSystem(watchMayBePaired: { true })
    system.routeToLoudspeaker(UUID())

    let session = try activate(system)

    #expect(session.mode == .videoChat)
    #expect(!session.categoryOptions.contains(.defaultToSpeaker))
    #expect(session.categoryOptions.contains(.allowBluetoothHFP))
    let configuration = LKRTCAudioSessionConfiguration.webRTC()
    #expect(configuration.category == session.category.rawValue)
    #expect(configuration.mode == session.mode.rawValue)
    #expect(configuration.categoryOptions == session.categoryOptions)
  }

  @Test(
    "a call read after the ring opened the app takes the route of its media",
    arguments: [true, false])
  func routeOfAReadCall(hasVideo: Bool) async throws {
    let system = CallKitSystem(watchMayBePaired: { true })

    await system.reportIncomingRead(uuid: UUID(), hasVideo: hasVideo)

    #expect(try activate(system).mode == (hasVideo ? .videoChat : .voiceChat))
  }

  @Test("a group ring that is over leaves the next call on the earpiece")
  func endedGroupRingRoutesNothing() throws {
    let system = CallKitSystem(watchMayBePaired: { true })

    system.reportGroupRing(uuid: UUID(), updatedTo: "Group call", hasVideo: false)

    #expect(try activate(system).mode == .voiceChat)
  }

  @Test("a pick of the earpiece after a loudspeaker start leaves the session in voice chat")
  func earpiecePickAfterLoudspeaker() throws {
    let session = try activate(CallKitSystem(watchMayBePaired: { true }))
    CallAudioSession.apply(loudspeaker: true, to: session)
    #expect(session.mode == .videoChat)

    CallAudioSession.apply(loudspeaker: false, to: session)

    #expect(session.mode == .voiceChat)
    #expect(LKRTCAudioSessionConfiguration.webRTC().mode == AVAudioSession.Mode.voiceChat.rawValue)
    #expect(!CallAudioSession.isLoudspeaker)
  }

  @Test("a re-activation keeps the route the person picked")
  func reactivationKeepsThePick() throws {
    let system = CallKitSystem(watchMayBePaired: { true })
    system.routeToLoudspeaker(UUID())
    _ = try activate(system)
    CallAudioSession.apply(loudspeaker: false)

    let session = try activate(system)

    #expect(session.mode == .voiceChat)
  }
}

@Test(
  "a group call shows on the system under the given wording, with the generic handle and no grouping"
)
func groupCallUpdate() {
  let update = CallKitSystem.update(hasVideo: true, name: "Group call")
  #expect(update.localizedCallerName == "Group call")
  #expect(update.remoteHandle == CXHandle(type: .generic, value: "Nyx"))
  #expect(update.hasVideo)
  #expect(!update.supportsGrouping && !update.supportsUngrouping && !update.supportsHolding)
}
