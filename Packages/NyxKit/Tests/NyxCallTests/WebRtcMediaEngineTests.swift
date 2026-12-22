import LiveKitWebRTC
import NyxCallProtocol
import Testing

@testable import NyxCall

@Suite(.serialized) struct WebRtcMediaEngineTests {
  @Test(
    "a mute before the call connects keeps the microphone off at connect and after an ICE restart")
  func muteBeforeConnectHolds() async throws {
    let engine = WebRtcMediaEngine()
    let grant = IceServersGrant(
      servers: [TurnServer(urls: ["turn:127.0.0.1:3478"], username: "u", credential: "p")],
      ttlSeconds: 600)
    _ = try await engine.createOffer(media: [.audio], cameraEnabled: false, grant: grant)
    let connection = try #require(engine.currentConnection)
    #expect(!engine.sendsMicrophone)

    await engine.setMuted(true)
    engine.peerConnection(connection, didChange: LKRTCIceConnectionState.connected)
    #expect(!engine.sendsMicrophone)
    engine.peerConnection(connection, didChange: LKRTCIceConnectionState.disconnected)
    engine.peerConnection(connection, didChange: LKRTCIceConnectionState.connected)
    #expect(!engine.sendsMicrophone)

    await engine.setMuted(false)
    #expect(engine.sendsMicrophone)
    await engine.close()
  }
}
