import AVFoundation
import Foundation
import LiveKitWebRTC
import NyxCallProtocol
import NyxFoundation
import NyxNavia
import os

/// Builds the engine of one call over the shared peer connection factory.
public struct WebRtcMediaEngineFactory: CallMediaEngineFactory {
  public init() {}

  public func make() -> any CallMediaEngine { WebRtcMediaEngine() }

  public func setAudioEnabled(_ enabled: Bool) async {
    WebRtcMediaEngine.setSharedAudioEnabled(enabled)
  }
}

/// The WebRTC half of a call (`docs/protocols/calls.md`, "Media"): one PeerConnection that gathers
/// relay candidates only, bundles everything, requires RTCP mux and negotiates Opus and VP8.
///
/// Every description it returns has had its non-relay candidates removed and its related
/// addresses blanked (`SdpRelayFilter`); every remote description and candidate is filtered the
/// same way before libwebrtc sees it. These are the only SDP edits of the design.
///
/// The audio session is manual (`LKRTCAudioSession.useManualAudio`): audio starts only after
/// CallKit activates the session (`setAudioEnabled(true)`), because capturing before it would fail
/// or steal the route.
///
/// LiveKit's libwebrtc takes the category and mode of its WebRTC configuration from the session as
/// it stands when the configuration is first read, solo ambient on a fresh launch. The voice
/// processing unit cannot start in that category, and the call has no audio either way, so the
/// configuration is set here, before anything reads it, and each call sets it again
/// (`CallAudioSession`).
public final class WebRtcMediaEngine: NSObject, CallMediaEngine, @unchecked Sendable {
  nonisolated(unsafe) private static let factory: LKRTCPeerConnectionFactory = {
    LKRTCAudioSessionConfiguration.setWebRTC(
      CallAudioSession.webRTCConfiguration(loudspeaker: false))
    LKRTCAudioSession.sharedInstance().useManualAudio = true
    return LKRTCPeerConnectionFactory(
      encoderFactory: Vp8EncoderFactory(), decoderFactory: Vp8DecoderFactory())
  }()

  public let events: AsyncStream<CallMediaEvent>
  private let eventSink: AsyncStream<CallMediaEvent>.Continuation
  private let log = NyxLog(.app)

  private let lock = OSAllocatedUnfairLock(initialState: State())

  private struct State: @unchecked Sendable {
    var connection: LKRTCPeerConnection?
    var audioTrack: LKRTCAudioTrack?
    var videoSource: LKRTCVideoSource?
    var videoTrack: LKRTCVideoTrack?
    var capturer: LKRTCCameraVideoCapturer?
    var position: AVCaptureDevice.Position = .front
    var gatherSignal: AsyncStream<Void>.Continuation?
    var halfTrickleDone = false
    var pendingCandidates: [CallCandidate] = []
    var batchTask: Task<Void, Never>?
    var localUfrag = ""
    var remoteRelayAddresses: Set<String> = []
    var localRelayAddresses: Set<String> = []
    var remoteVideoTrack: LKRTCVideoTrack?
    var remoteFrames: RemoteFrameWatchdog?
    var turnUsernames: [String] = []
    /// The user's microphone switch; the track follows it once ICE connects.
    var microphoneWanted = true
    var connected = false
  }

  /// Makes the shared factory now, so its audio session setup runs before CallKit activates the
  /// session: a factory made later, by the first call's engine, would switch the audio off again
  /// after `didActivate` enabled it.
  public static func prepare() { _ = factory }

  /// The local and remote video, for the screens.
  public var localVideoTrack: LKRTCVideoTrack? { lock.withLock { $0.videoTrack } }
  public var remoteVideoTrack: LKRTCVideoTrack? { lock.withLock { $0.remoteVideoTrack } }
  /// Whether the camera in use is the front one; only its preview is mirrored, never what is sent.
  public var usesFrontCamera: Bool { lock.withLock { $0.position == .front } }
  /// Whether frames of the remote video are arriving now.
  public var remoteVideoIsLive: Bool { lock.withLock { $0.remoteFrames }?.isLive ?? false }
  /// Whether the microphone's track sends, and the connection, for the tests.
  var sendsMicrophone: Bool { lock.withLock { $0.audioTrack?.isEnabled ?? false } }
  var currentConnection: LKRTCPeerConnection? { lock.withLock { $0.connection } }

  /// The engine of the call in progress, for the video surfaces.
  public nonisolated(unsafe) static weak var active: WebRtcMediaEngine?

  public override init() {
    (events, eventSink) = AsyncStream.makeStream(of: CallMediaEvent.self)
    super.init()
    Self.active = self
  }

  // MARK: - Descriptions

  public func createOffer(media: Set<CallMedia>, cameraEnabled: Bool, grant: IceServersGrant)
    async throws -> String
  {
    let connection = try makeConnection(grant: grant)
    addTracks(connection, media: media, cameraEnabled: cameraEnabled, answering: false)
    let offer = try await createDescription(connection, offer: true, restart: false)
    return try await setLocalAndGather(connection, offer)
  }

  public func createAnswer(
    offerSdp: String, media: Set<CallMedia>, cameraEnabled: Bool, grant: IceServersGrant
  ) async throws -> String {
    let connection = try makeConnection(grant: grant)
    try await setRemote(connection, type: .offer, sdp: offerSdp)
    addTracks(connection, media: media, cameraEnabled: cameraEnabled, answering: true)
    let answer = try await createDescription(connection, offer: false, restart: false)
    return try await setLocalAndGather(connection, answer)
  }

  public func applyRemoteAnswer(sdp: String) async throws {
    guard let connection = lock.withLock({ $0.connection }) else { return }
    try await setRemote(connection, type: .answer, sdp: sdp)
  }

  public func applyRenegotiation(sdp: String) async throws -> String {
    guard let connection = lock.withLock({ $0.connection }) else { throw EngineError.noConnection }
    try await setRemote(connection, type: .offer, sdp: sdp)
    let answer = try await createDescription(connection, offer: false, restart: false)
    return try await setLocalAndGather(connection, answer)
  }

  public func createRenegotiation(reason: RenegotiateReason, media: Set<CallMedia>) async throws
    -> String
  {
    guard let connection = lock.withLock({ $0.connection }) else { throw EngineError.noConnection }
    if reason == .iceRestart { connection.restartIce() }
    if reason == .media, media.contains(.video) { prepareVideoSend(connection) }
    let offer = try await createDescription(
      connection, offer: true, restart: reason == .iceRestart)
    return try await setLocalAndGather(connection, offer)
  }

  public func rollbackLocalDescription() async {
    guard let connection = lock.withLock({ $0.connection }) else { return }
    let rollback = LKRTCSessionDescription(type: .rollback, sdp: "")
    await withCheckedContinuation { continuation in
      connection.setLocalDescription(rollback) { _ in continuation.resume() }
    }
  }

  public func addRemoteCandidates(ufrag: String, candidates: [CallCandidate], complete: Bool) async
  {
    guard let connection = lock.withLock({ $0.connection }) else { return }
    for candidate in candidates {
      // Only relay candidates, related address blanked; any other is dropped.
      guard let relay = SdpRelayFilter.relayCandidate(candidate.candidate) else { continue }
      if let address = SdpRelayFilter.address(of: relay) {
        lock.withLock { _ = $0.remoteRelayAddresses.insert(address) }
      }
      let ice = LKRTCIceCandidate(
        sdp: relay, sdpMLineIndex: candidate.sdpMLineIndex, sdpMid: candidate.sdpMid)
      await withCheckedContinuation { continuation in
        connection.add(ice) { _ in continuation.resume() }
      }
    }
  }

  public func updateTurnServers(_ grant: IceServersGrant) async -> Bool {
    guard let connection = lock.withLock({ $0.connection }) else { return false }
    guard connection.setConfiguration(Self.configuration(grant)) else {
      log.warning("The refreshed TURN servers were refused")
      return false
    }
    lock.withLock { $0.turnUsernames = grant.usernames }
    return true
  }

  // MARK: - Policy

  public func relayGuardPasses() async -> Bool {
    guard let connection = lock.withLock({ $0.connection }) else { return false }
    if await selectedPairIsRelay(connection) { return true }
    // A remote candidate learned from connectivity checks before its `ice` batch arrives is typed
    // prflx; it is re-checked after gathering completes or 2 s.
    try? await Task.sleep(for: .milliseconds(CallConstants.remoteStatsRecheckMs))
    return await selectedPairIsRelay(connection)
  }

  private func selectedPairIsRelay(_ connection: LKRTCPeerConnection) async -> Bool {
    let report: LKRTCStatisticsReport = await withCheckedContinuation { continuation in
      connection.statistics { continuation.resume(returning: $0) }
    }
    let stats = report.statistics
    guard
      let transport = stats.values.first(where: { $0.type == "transport" }),
      let pairID = transport.values["selectedCandidatePairId"] as? String,
      let pair = stats[pairID],
      let localID = pair.values["localCandidateId"] as? String,
      let remoteID = pair.values["remoteCandidateId"] as? String,
      let local = stats[localID], let remote = stats[remoteID]
    else { return false }
    guard local.values["candidateType"] as? String == "relay",
      local.values["relayProtocol"] != nil,
      let localAddress = local.values["address"] as? String ?? local.values["ip"] as? String,
      let localPort = (local.values["port"] as? NSNumber)?.intValue,
      lock.withLock({ $0.localRelayAddresses.contains("\(localAddress):\(localPort)") })
    else { return false }
    let remoteType = remote.values["candidateType"] as? String
    if remoteType == "relay" { return true }
    guard remoteType == "prflx" else { return false }
    let address = remote.values["address"] as? String ?? remote.values["ip"] as? String
    let port = (remote.values["port"] as? NSNumber)?.intValue
    guard let address, let port else { return false }
    return lock.withLock { $0.remoteRelayAddresses.contains("\(address):\(port)") }
  }

  // MARK: - Controls

  public func setMuted(_ muted: Bool) async {
    lock.withLock { state in
      state.microphoneWanted = !muted
      if state.connected { state.audioTrack?.isEnabled = !muted }
    }
  }

  public func setCameraEnabled(_ enabled: Bool) async {
    lock.withLock { $0.videoTrack?.isEnabled = enabled }
    if enabled { startCapture() } else { stopCapture() }
  }

  public func flipCamera() async {
    lock.withLock { $0.position = $0.position == .front ? .back : .front }
    stopCapture()
    startCapture()
  }

  public func setAudioEnabled(_ enabled: Bool) async { Self.setSharedAudioEnabled(enabled) }

  /// Whether WebRTC was last told the session is active. Each `audioSessionDidActivate` and
  /// `audioSessionDidDeactivate` moves its activation count, which decides whether it activates the
  /// session again after an interruption, so only a change is reported.
  private static let reportedActive = OSAllocatedUnfairLock(initialState: false)

  /// The audio session is the process's, not one call's: a call whose media already closed still
  /// turns it off when CallKit deactivates it. A group call's deactivation comes here with no
  /// activation before it; it reports nothing, and LiveKit's audio engine does not follow this
  /// session.
  static func setSharedAudioEnabled(_ enabled: Bool) {
    _ = factory
    let session = LKRTCAudioSession.sharedInstance()
    let changed = reportedActive.withLock { reported in
      defer { reported = enabled }
      return reported != enabled
    }
    if changed {
      if enabled {
        session.audioSessionDidActivate(AVAudioSession.sharedInstance())
      } else {
        session.audioSessionDidDeactivate(AVAudioSession.sharedInstance())
      }
    }
    session.isAudioEnabled = enabled
  }

  public func close() async {
    stopCapture()
    let taken: (LKRTCPeerConnection?, Task<Void, Never>?, LKRTCAudioTrack?) = lock.withLock {
      state in
      let result = (state.connection, state.batchTask, state.audioTrack)
      state = State()
      return result
    }
    taken.1?.cancel()
    // The audio engine stops the microphone when every send stream is muted, never when a
    // connection that has not sent is closed, so a call that ends before it connects mutes first
    taken.2?.isEnabled = false
    taken.0?.delegate = nil
    taken.0?.close()
    let module = Self.factory.audioDeviceModule
    if module.isRecording {
      log.warning("The microphone was still recording after the call closed")
      module.stopRecording()
    }
    eventSink.finish()
  }

  // MARK: - Building

  /// The `outcome` of `call.setup` for the failures this engine has: nyx-android's numbers, which
  /// count its failure list from 1.
  private static let setupConfigurationRefused = 2
  private static let setupNoLocalDescription = 4

  private enum EngineError: Error {
    case noConnection
    case noDescription
    case rejected
  }

  private static func configuration(_ grant: IceServersGrant) -> LKRTCConfiguration {
    let configuration = LKRTCConfiguration()
    configuration.iceServers = grant.servers.map {
      LKRTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential)
    }
    configuration.iceTransportPolicy = .relay
    configuration.bundlePolicy = .maxBundle
    configuration.rtcpMuxPolicy = .require
    configuration.sdpSemantics = .unifiedPlan
    configuration.continualGatheringPolicy = .gatherContinually
    configuration.iceCandidatePoolSize = 0
    return configuration
  }

  private func makeConnection(grant: IceServersGrant) throws -> LKRTCPeerConnection {
    let constraints = LKRTCMediaConstraints(
      mandatoryConstraints: nil, optionalConstraints: ["DtlsSrtpKeyAgreement": "true"])
    guard
      let connection = Self.factory.peerConnection(
        with: Self.configuration(grant), constraints: constraints, delegate: self)
    else {
      Diag.event(.callSetup, (.outcome, Self.setupConfigurationRefused), (.ice, 0))
      throw EngineError.noConnection
    }
    lock.withLock {
      $0.connection = connection
      $0.turnUsernames = grant.usernames
    }
    return connection
  }

  /// Echo cancellation, noise suppression, gain control and the high-pass filter, each by the
  /// platform's voice processing where it has it, as LiveKit's own capture asks. A source made
  /// without them may capture raw, and a phone on the loudspeaker then sends the other side its
  /// own voice back.
  private static func voiceConstraints() -> LKRTCMediaConstraints {
    LKRTCMediaConstraints(
      mandatoryConstraints: nil,
      optionalConstraints: [
        "googEchoCancellation": "true", "googAutoGainControl": "true",
        "googNoiseSuppression": "true", "googHighpassFilter": "true",
        "echoCancellationMode": "auto", "autoGainControlMode": "auto",
        "noiseSuppressionMode": "auto", "highPassFilterMode": "auto",
      ])
  }

  /// Audio sendrecv always; video sendrecv when the camera is on, `inactive` (offer) or
  /// `recvonly` (answer) otherwise, so an upgrade is a direction change.
  private func addTracks(
    _ connection: LKRTCPeerConnection, media: Set<CallMedia>, cameraEnabled: Bool,
    answering: Bool
  ) {
    let audioSource = Self.factory.audioSource(with: Self.voiceConstraints())
    let audio = Self.factory.audioTrack(with: audioSource, trackId: "nyx-a0")
    // The audio engine records while a track with a source is unmuted, sent or not: the track
    // stays muted until ICE connects, so a call that is never answered never records
    audio.isEnabled = false
    let processing = audio.setAudioProcessingOptions(.communication())
    if !processing.isSuccess {
      log.warning("Echo cancellation was refused: \(processing.code.rawValue)")
    }
    let videoSource = Self.factory.videoSource()
    let video = Self.factory.videoTrack(with: videoSource, trackId: "nyx-v0")
    video.isEnabled = cameraEnabled
    lock.withLock {
      $0.audioTrack = audio
      $0.videoSource = videoSource
      $0.videoTrack = video
    }

    if answering {
      for transceiver in connection.transceivers {
        switch transceiver.mediaType {
        case .audio:
          transceiver.sender.track = audio
          transceiver.setDirection(.sendRecv, error: nil)
        case .video:
          if cameraEnabled {
            transceiver.sender.track = video
            transceiver.setDirection(.sendRecv, error: nil)
          } else {
            transceiver.setDirection(.recvOnly, error: nil)
          }
        default:
          break
        }
      }
    } else {
      let audioInit = LKRTCRtpTransceiverInit()
      audioInit.direction = .sendRecv
      let audioTransceiver = connection.addTransceiver(of: .audio, init: audioInit)
      audioTransceiver?.sender.track = audio

      let videoInit = LKRTCRtpTransceiverInit()
      videoInit.direction = media.contains(.video) && cameraEnabled ? .sendRecv : .inactive
      let videoTransceiver = connection.addTransceiver(of: .video, init: videoInit)
      if media.contains(.video) { videoTransceiver?.sender.track = video }
    }
    if cameraEnabled { startCapture() }
  }

  /// The video line becomes `sendrecv` with our track on it: the offer of an upgrade to video.
  private func prepareVideoSend(_ connection: LKRTCPeerConnection) {
    guard let video = lock.withLock({ $0.videoTrack }) else { return }
    for transceiver in connection.transceivers where transceiver.mediaType == .video {
      transceiver.sender.track = video
      transceiver.setDirection(.sendRecv, error: nil)
    }
  }

  private func startCapture() {
    #if !targetEnvironment(simulator)
      let (source, position) = lock.withLock { ($0.videoSource, $0.position) }
      guard let source else { return }
      let capturer = LKRTCCameraVideoCapturer(delegate: source)
      let device = LKRTCCameraVideoCapturer.captureDevices().first { $0.position == position }
      guard let device,
        let format = LKRTCCameraVideoCapturer.supportedFormats(for: device).first(where: {
          CMVideoFormatDescriptionGetDimensions($0.formatDescription).width >= 640
        }) ?? LKRTCCameraVideoCapturer.supportedFormats(for: device).first
      else { return }
      capturer.startCapture(with: device, format: format, fps: 24)
      lock.withLock { $0.capturer = capturer }
    #endif
  }

  private func stopCapture() {
    let capturer = lock.withLock { state -> LKRTCCameraVideoCapturer? in
      defer { state.capturer = nil }
      return state.capturer
    }
    capturer?.stopCapture()
  }

  private func createDescription(
    _ connection: LKRTCPeerConnection, offer: Bool, restart: Bool
  ) async throws -> LKRTCSessionDescription {
    let constraints = LKRTCMediaConstraints(
      mandatoryConstraints: restart ? ["IceRestart": "true"] : nil, optionalConstraints: nil)
    return try await withCheckedThrowingContinuation { continuation in
      let handler: (LKRTCSessionDescription?, (any Error)?) -> Void = { description, error in
        if let description {
          continuation.resume(returning: description)
        } else {
          continuation.resume(throwing: error ?? EngineError.noDescription)
        }
      }
      if offer {
        connection.offer(for: constraints, completionHandler: handler)
      } else {
        connection.answer(for: constraints, completionHandler: handler)
      }
    }
  }

  /// Sets `description` as the local one, waits for gathering to complete or 1.5 s, and returns
  /// the relay-only text of the local description, with the candidates gathered so far
  /// (half-trickle). Later candidates go out in `ice` batches.
  private func setLocalAndGather(
    _ connection: LKRTCPeerConnection, _ description: LKRTCSessionDescription
  ) async throws -> String {
    let (signal, continuation) = AsyncStream.makeStream(of: Void.self)
    lock.withLock {
      $0.gatherSignal = continuation
      $0.halfTrickleDone = false
    }
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
      connection.setLocalDescription(description) { error in
        if let error { done.resume(throwing: error) } else { done.resume() }
      }
    }
    await withTaskGroup(of: Void.self) { group in
      group.addTask { for await _ in signal { return } }
      group.addTask { try? await Task.sleep(for: .milliseconds(CallConstants.halfTrickleWaitMs)) }
      await group.next()
      group.cancelAll()
    }
    guard let local = connection.localDescription?.sdp else {
      Diag.event(.callSetup, (.outcome, Self.setupNoLocalDescription), (.ice, 0))
      throw EngineError.noDescription
    }
    let filtered = SdpRelayFilter.filter(local)
    if filtered.removedCandidates > 0 { log.error("A non-relay candidate was gathered") }
    // The ufrag is set before the batches may leave. A gathering that completed while we waited is
    // in the description whole, so no `ice{complete}` follows it.
    let addresses = Self.relayAddresses(in: filtered.sdp)
    lock.withLock {
      $0.gatherSignal = nil
      $0.localUfrag = SdpRelayFilter.iceUfrag(of: filtered.sdp) ?? ""
      $0.localRelayAddresses.formUnion(addresses)
      $0.halfTrickleDone = true
    }
    return filtered.sdp
  }

  private func setRemote(
    _ connection: LKRTCPeerConnection, type: RTCSdpTypeValue, sdp: String
  ) async throws {
    let filtered = SdpRelayFilter.filter(sdp)
    collectRemoteRelayAddresses(filtered.sdp)
    let description = LKRTCSessionDescription(type: type.sdpType, sdp: filtered.sdp)
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
      connection.setRemoteDescription(description) { error in
        if let error { done.resume(throwing: error) } else { done.resume() }
      }
    }
  }

  private func collectRemoteRelayAddresses(_ sdp: String) {
    let found = Self.relayAddresses(in: sdp)
    lock.withLock { $0.remoteRelayAddresses.formUnion(found) }
  }

  private static func relayAddresses(in sdp: String) -> Set<String> {
    var addresses = Set<String>()
    for line in sdp.split(whereSeparator: \.isNewline) where line.hasPrefix("a=candidate:") {
      if let address = SdpRelayFilter.address(of: String(line)) { addresses.insert(address) }
    }
    return addresses
  }

  fileprivate func enqueueLocal(_ candidate: LKRTCIceCandidate) {
    // Only relay candidates, related address blanked, ever leave the device.
    guard let relay = SdpRelayFilter.relayCandidate(candidate.sdp) else {
      log.error("A non-relay candidate was dropped")
      return
    }
    let item = CallCandidate(
      candidate: relay, sdpMid: candidate.sdpMid, sdpMLineIndex: candidate.sdpMLineIndex)
    let address = SdpRelayFilter.address(of: relay)
    let flushNow: Bool = lock.withLock { state in
      if let address { state.localRelayAddresses.insert(address) }
      guard state.halfTrickleDone else { return false }
      state.pendingCandidates.append(item)
      if state.pendingCandidates.count >= CallConstants.iceBatchMax { return true }
      if state.batchTask == nil {
        state.batchTask = Task { [weak self] in
          try? await Task.sleep(for: .milliseconds(CallConstants.iceBatchMs))
          guard !Task.isCancelled else { return }
          self?.flush(complete: false)
        }
      }
      return false
    }
    if flushNow { flush(complete: false) }
  }

  fileprivate func flush(complete: Bool) {
    let batch: (String, [CallCandidate])? = lock.withLock { state in
      state.batchTask?.cancel()
      state.batchTask = nil
      guard !state.localUfrag.isEmpty, !state.pendingCandidates.isEmpty || complete else {
        return nil
      }
      let candidates = state.pendingCandidates
      state.pendingCandidates = []
      return (state.localUfrag, candidates)
    }
    guard let (ufrag, candidates) = batch else { return }
    eventSink.yield(.localCandidates(ufrag: ufrag, candidates: candidates, complete: complete))
  }
}

/// `RTCSdpType` under another name, so the engine's helpers read without the prefix.
private enum RTCSdpTypeValue {
  case offer
  case answer

  var sdpType: LKRTCSdpType {
    switch self {
    case .offer: .offer
    case .answer: .answer
    }
  }
}

extension WebRtcMediaEngine: LKRTCPeerConnectionDelegate {
  public func peerConnection(
    _ peerConnection: LKRTCPeerConnection, didChange stateChanged: LKRTCSignalingState
  ) {}

  public func peerConnection(_ peerConnection: LKRTCPeerConnection, didAdd stream: LKRTCMediaStream)
  {}

  public func peerConnection(
    _ peerConnection: LKRTCPeerConnection, didRemove stream: LKRTCMediaStream
  ) {}

  public func peerConnectionShouldNegotiate(_ peerConnection: LKRTCPeerConnection) {}

  public func peerConnection(
    _ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceConnectionState
  ) {
    switch newState {
    case .connected, .completed:
      lock.withLock { state in
        guard !state.connected else { return }
        state.connected = true
        state.audioTrack?.isEnabled = state.microphoneWanted
      }
      logAudioProcessing()
      eventSink.yield(.iceState(.connected))
    case .disconnected: eventSink.yield(.iceState(.disconnected))
    case .failed: eventSink.yield(.iceState(.failed))
    default: break
    }
  }

  public func peerConnection(
    _ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceGatheringState
  ) {
    guard newState == .complete else { return }
    let sendNow = lock.withLock { state -> Bool in
      state.gatherSignal?.yield()
      return state.halfTrickleDone
    }
    if sendNow { flush(complete: true) }
  }

  public func peerConnection(
    _ peerConnection: LKRTCPeerConnection, didGenerate candidate: LKRTCIceCandidate
  ) {
    enqueueLocal(candidate)
  }

  public func peerConnection(
    _ peerConnection: LKRTCPeerConnection, didRemove candidates: [LKRTCIceCandidate]
  ) {}

  public func peerConnection(
    _ peerConnection: LKRTCPeerConnection, didOpen dataChannel: LKRTCDataChannel
  ) {}

  public func peerConnection(
    _ peerConnection: LKRTCPeerConnection, didStartReceivingOn transceiver: LKRTCRtpTransceiver
  ) {
    if let track = transceiver.receiver.track as? LKRTCVideoTrack {
      let frames = RemoteFrameWatchdog()
      let (oldTrack, oldFrames) = lock.withLock { ($0.remoteVideoTrack, $0.remoteFrames) }
      if let oldTrack, let oldFrames { oldTrack.remove(oldFrames) }
      track.add(frames)
      lock.withLock {
        $0.remoteVideoTrack = track
        $0.remoteFrames = frames
      }
      eventSink.yield(.remoteVideo(true))
    }
  }
}

extension WebRtcMediaEngine {
  /// Which echo cancellation runs and where the audio goes, once a call connects. It names no one,
  /// and it is a warning so that it stays in the device log, which keeps no info lines.
  func logAudioProcessing() {
    let echo = Self.factory.audioProcessingState.echoCancellation
    let module = Self.factory.audioDeviceModule
    let platform = module.platformAudioProcessingState
    let session = AVAudioSession.sharedInstance()
    let output = session.currentRoute.outputs.first?.portType.rawValue ?? "none"
    log.warning(
      "Call audio: echo cancellation effective \(echo.effective.rawValue), software "
        + "\(echo.isSoftwareActive), platform \(echo.isPlatformActive); voice processing "
        + "requested \(platform.isVoiceProcessingEnabledRequested) active "
        + "\(platform.isVoiceProcessingEnabledActive) bypassed \(module.isVoiceProcessingBypassed); "
        + "engine running \(module.isEngineRunning); session \(session.category.rawValue) "
        + "\(session.mode.rawValue) options \(session.categoryOptions.rawValue); output \(output)")
  }
}

// libwebrtc's objects are thread-safe by contract; the engine holds them under its lock.
// swift-format-ignore: AvoidRetroactiveConformances
extension LKRTCPeerConnection: @retroactive @unchecked Sendable {}
// swift-format-ignore: AvoidRetroactiveConformances
extension LKRTCAudioTrack: @retroactive @unchecked Sendable {}
// swift-format-ignore: AvoidRetroactiveConformances
extension LKRTCVideoTrack: @retroactive @unchecked Sendable {}
// swift-format-ignore: AvoidRetroactiveConformances
extension LKRTCVideoSource: @retroactive @unchecked Sendable {}
// swift-format-ignore: AvoidRetroactiveConformances
extension LKRTCCameraVideoCapturer: @retroactive @unchecked Sendable {}
// swift-format-ignore: AvoidRetroactiveConformances
extension LKRTCSessionDescription: @retroactive @unchecked Sendable {}
// swift-format-ignore: AvoidRetroactiveConformances
extension LKRTCStatisticsReport: @retroactive @unchecked Sendable {}
