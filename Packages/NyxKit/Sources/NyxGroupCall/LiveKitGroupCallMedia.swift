import CryptoKit
import Foundation
import LiveKit
import NyxCallProtocol
import NyxFoundation
import os

/// The media of a remote publication, started and stopped on this phone only.
protocol GroupCallTrack: Sendable {
  func start() async throws
  func stop() async throws
}

/// A remote publication as the receiving rule reads and moves it.
protocol GroupCallPublication: Sendable {
  var source: Track.Source { get }
  var encryptionType: EncryptionType { get }
  var isMuted: Bool { get }
  var isSubscribed: Bool { get }
  var media: (any GroupCallTrack)? { get }
  func set(subscribed: Bool) async throws
}

extension Track: GroupCallTrack {}

extension RemoteTrackPublication: GroupCallPublication {
  var media: (any GroupCallTrack)? { track }
}

/// The room of a group call on the LiveKit Swift SDK (`docs/protocols/group-calls.md`, "Media").
///
/// - Relay-only ICE with the TURN servers of the join grant, so the SFU and the phone's address
///   never meet.
/// - Frame encryption with one sender key per participant (`sharedKey` off), HKDF (both SDKs offer
///   it), a ring of 16, a ratchet window of 16 and the call id as the ratchet salt. Only media is
///   encrypted: the data channel carries the key messages and has its own ratchet encryption. A
///   frame whose key has not arrived is dropped, not shown or played.
/// - Nothing is subscribed by itself: a track is received only while its participant's pid is
///   proven and the track is frame-encrypted with GCM. The SDK would play a track published
///   without encryption, from anyone in the room. When the rule says no to a publication, the
///   track it holds is stopped on this phone as well as unsubscribed, and only a publication inside
///   the rule is drawn.
/// - The SDK keys remote participants by identity and may swap a participant's session in place
///   when a pid joins again. A new session of a pid is reported as a leave and a join.
/// - The audio session belongs to CallKit: LiveKit's automatic configuration is off, so it neither
///   sets a category nor deactivates the session CallKit owns.
public final class LiveKitGroupCallMedia: NSObject, GroupCallMedia, RoomDelegate,
  @unchecked Sendable
{
  /// The room of the call in progress, for the video tiles.
  nonisolated(unsafe) public static weak var active: LiveKitGroupCallMedia?

  public let events: AsyncStream<GroupCallMediaEvent>
  private let sink: AsyncStream<GroupCallMediaEvent>.Continuation
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let log = NyxLog(.app)
  /// The video publications of a pid as the tiles read them, in place of the room's in the tests.
  nonisolated(unsafe) var videoPublications: ((String) -> [any GroupCallPublication])?

  private struct State: @unchecked Sendable {
    var room: Room?
    var keys: BaseKeyProvider?
    var ownPid = ""
    /// The key bytes we send to the others for each index, as the wire carries them.
    var own: [Int: Data] = [:]
    var announced: Set<String> = []
    /// The participant session of each pid in the room.
    var sessions: [String: String] = [:]
    var proven: Set<String> = []
    var closing = false
    var pendingKey: Data?
  }

  /// How long the first audio statistics are awaited before the media is taken as relayed by the
  /// ICE policy alone.
  private static let relayCheckSeconds = 6

  /// The SDK writes room names, participants and server addresses to the system log. It takes its
  /// logger once, at its first line, so this comes before anything of it is made.
  private static let silenceSDK: Void = LiveKitSDK.disableLogging()

  public override init() {
    let (stream, continuation) = AsyncStream.makeStream(of: GroupCallMediaEvent.self)
    events = stream
    sink = continuation
    super.init()
    Self.silenceSDK
  }

  public func prepare(callId: String, pid: String) async {
    let provider = BaseKeyProvider(
      options: KeyProviderOptions(
        sharedKey: false, ratchetSalt: GroupCallKeyWire.ratchetSalt(callId: callId),
        ratchetWindowSize: 16, uncryptedMagicBytes: GroupCallKeyWire.magicBytes,
        failureTolerance: -1,
        keyRingSize: Int32(GroupCallKeyPlan.ringSize), discardFrameWhenCryptorNotReady: true,
        keyDerivationAlgorithm: .hkdf, keySize: .bits256))
    state.withLock {
      $0.keys = provider
      $0.ownPid = pid
      $0.own = [:]
      $0.pendingKey = nil
    }
  }

  public func connect(grant: GroupCallJoinGrant) async throws {
    guard let provider = state.withLock({ $0.keys }) else { return }
    AudioManager.shared.audioSession.isAutomaticConfigurationEnabled = false
    let room = Room(delegate: self)
    Self.active = self
    state.withLock {
      $0.room = room
      $0.announced = []
      $0.sessions = [:]
      $0.proven = []
      $0.closing = false
    }
    let servers = grant.ice.servers.map {
      IceServer(urls: $0.urls, username: $0.username, credential: $0.credential)
    }
    try await room.connect(
      url: grant.sfuURL, token: grant.token,
      connectOptions: ConnectOptions(
        autoSubscribe: false, iceServers: servers, iceTransportPolicy: .relay,
        enableMicrophone: false),
      roomOptions: Self.roomOptions(keyProvider: provider))
    for participant in room.remoteParticipants.values {
      if let pid = participant.identity?.stringValue, announce(pid) {
        session(of: participant)
        sink.yield(.peerPresent(pid))
      }
    }
    sink.yield(.peers(snapshot(of: room)))
  }

  /// The key provider of the call, for the tests.
  var keyProvider: BaseKeyProvider? { state.withLock { $0.keys } }

  /// Media encryption only: `encryptionOptions:` would also encrypt the data packets, and the key
  /// messages, which carry their own ratchet encryption, would be dropped.
  static func roomOptions(keyProvider: BaseKeyProvider) -> RoomOptions {
    silenceSDK
    return RoomOptions(
      adaptiveStream: true, dynacast: true,
      e2eeOptions: E2EEOptions(keyProvider: keyProvider, encryptionType: .gcm))
  }

  /// The screen track of the participant `pid`.
  func screenTrack(of pid: String) -> VideoTrack? {
    remoteVideoTrack(.screenShareVideo, of: pid)
  }

  /// The camera track of the participant `pid`, or of ourselves when `pid` is nil.
  func cameraTrack(of pid: String?) -> VideoTrack? {
    if let pid { return remoteVideoTrack(.camera, of: pid) }
    return state.withLock { $0.room }?.localParticipant.firstCameraVideoTrack
  }

  private func remoteVideoTrack(_ source: Track.Source, of pid: String) -> VideoTrack? {
    let (room, proven) = state.withLock { ($0.room, $0.proven.contains(pid)) }
    let publications =
      videoPublications?(pid)
      ?? room?.remoteParticipants[Participant.Identity(from: pid)]?.videoTracks
      .compactMap { $0 as? RemoteTrackPublication } ?? []
    return Self.shown(source, of: publications, proven: proven)?.media as? VideoTrack
  }

  public func disconnect() async {
    let room = state.withLock { state -> Room? in
      state.closing = true
      let room = state.room
      state.room = nil
      return room
    }
    await room?.disconnect()
    sink.yield(.disconnected(failed: false))
  }

  public func setMicrophone(enabled: Bool) async {
    let room = state.withLock { $0.room }
    do {
      try await room?.localParticipant.setMicrophone(enabled: enabled)
    } catch {
      log.debug("Microphone change failed")
    }
    if enabled { await checkRelay() }
  }

  public func setCamera(enabled: Bool) async {
    let room = state.withLock { $0.room }
    do {
      try await room?.localParticipant.setCamera(enabled: enabled)
    } catch {
      log.debug("Camera change failed")
    }
  }

  public func flipCamera() async {
    let track = state.withLock { $0.room }?.localParticipant.firstCameraPublication?.track
    guard let capturer = (track as? LocalVideoTrack)?.capturer as? CameraCapturer else { return }
    do {
      try await capturer.switchCameraPosition()
    } catch {
      log.debug("Camera flip failed")
    }
  }

  public func send(_ payload: Data, to pid: String) async throws {
    guard let room = state.withLock({ $0.room }) else { return }
    try await room.localParticipant.publish(
      data: payload,
      options: DataPublishOptions(
        destinationIdentities: [Participant.Identity(from: pid)], topic: "nyx", reliable: true))
  }

  public func makeOwnKey(at index: Int) async -> Data? {
    guard provider() != nil else { return nil }
    let bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    state.withLock { $0.pendingKey = bytes }
    return bytes
  }

  public func ownKey(at index: Int) async -> Data? {
    state.withLock { $0.own[index] }
  }

  public func pendingOwnKey() async -> Data? {
    state.withLock { $0.pendingKey }
  }

  public func ratchetOwnKey() async -> (index: Int, key: Data)? {
    guard let (keys, pid) = provider() else { return nil }
    let index = keys.getCurrentKeyIndex()
    guard let key = keys.ratchetKey(participantId: pid, index: index) else { return nil }
    state.withLock { $0.own[Int(index)] = key }
    return (Int(index), key)
  }

  public func activateOwnKey(at index: Int) async {
    guard let (keys, pid) = provider() else { return }
    if let key = state.withLock({ state -> Data? in
      defer { state.pendingKey = nil }
      return state.pendingKey
    }) {
      keys.setKey(
        keyData: key, participantId: pid, index: Int32(index))
      state.withLock { $0.own[index] = key }
    }
    keys.setCurrentKeyIndex(Int32(index))
  }

  public func setKey(_ key: Data, of pid: String, at index: Int) async {
    state.withLock { $0.keys }?.setKey(keyData: key, participantId: pid, index: Int32(index))
  }

  /// The provider has no delete, so every index of the leaver is overwritten with random bytes: a
  /// participant that kept its copy and returns under the leaver's pid is heard by nobody.
  public func dropKeys(of pid: String) async {
    overwriteKeys(of: pid)
  }

  private func overwriteKeys(of pid: String) {
    guard let provider = state.withLock({ $0.keys }) else { return }
    for index in 0..<GroupCallKeyPlan.ringSize {
      let random = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
      provider.setKey(keyData: random, participantId: pid, index: Int32(index))
    }
  }

  public func setProven(_ pids: Set<String>) async {
    guard
      let room = state.withLock({ state -> Room? in
        state.proven = pids
        return state.room
      })
    else { return }
    for participant in room.remoteParticipants.values {
      for case let publication as RemoteTrackPublication in participant.trackPublications.values {
        await subscribe(publication, of: participant)
      }
    }
  }

  /// Whether a remote track may be received: still published, frame-encrypted with GCM and from a
  /// proven pid.
  static func mayReceive(encryption: EncryptionType, proven: Bool, published: Bool) -> Bool {
    published && encryption == .gcm && proven
  }

  /// Brings a remote publication in line with the rule. The track of one that may not be received
  /// is stopped before the unsubscribe, which may do nothing or fail; a track that may be received
  /// again is started. The rule is read again at the end, so a proof that changed while the room
  /// was asked is applied too.
  static func settle(_ publication: some GroupCallPublication, allowed: () -> Bool) async throws {
    var wanted: Bool
    var started: (any GroupCallTrack)?
    repeat {
      wanted = allowed()
      if wanted {
        try await publication.set(subscribed: true)
        started = publication.media
        try await started?.start()
      } else {
        // The publication may have let go of the track started above
        try? await started?.stop()
        try? await publication.media?.stop()
        try? await publication.set(subscribed: false)
      }
    } while wanted != allowed()
  }

  /// The publication of `source` a tile may draw: subscribed, not muted and inside the rule.
  static func shown(
    _ source: Track.Source, of publications: [any GroupCallPublication], proven: Bool
  ) -> (any GroupCallPublication)? {
    publications.first {
      $0.source == source && !$0.isMuted && $0.isSubscribed
        && mayReceive(encryption: $0.encryptionType, proven: proven, published: true)
    }
  }

  // MARK: - RoomDelegate

  public func room(_ room: Room, participantDidConnect participant: RemoteParticipant) {
    guard let pid = participant.identity?.stringValue else { return }
    session(of: participant)
    if announce(pid) { sink.yield(.peerJoined(pid)) }
    sink.yield(.peers(snapshot(of: room)))
  }

  /// The leave of a session that was already replaced by a newer one of the pid is not a leave.
  public func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) {
    guard let pid = participant.identity?.stringValue else { return }
    let sid = participant.sid?.stringValue
    let current = state.withLock { state -> Bool in
      guard sid == nil || state.sessions[pid] == nil || state.sessions[pid] == sid else {
        return false
      }
      state.announced.remove(pid)
      state.sessions[pid] = nil
      state.proven.remove(pid)
      return true
    }
    guard current else { return }
    sink.yield(.peerLeft(pid))
    sink.yield(.peers(snapshot(of: room)))
  }

  public func room(
    _ room: Room, participant: RemoteParticipant,
    didPublishTrack publication: RemoteTrackPublication
  ) {
    session(of: participant)
    Task { await subscribe(publication, of: participant) }
  }

  public func room(_ room: Room, didUpdateSpeakingParticipants participants: [Participant]) {
    sink.yield(.peers(snapshot(of: room)))
  }

  public func room(
    _ room: Room, participant: Participant, trackPublication: TrackPublication,
    didUpdateIsMuted isMuted: Bool
  ) {
    sink.yield(.peers(snapshot(of: room)))
  }

  public func room(
    _ room: Room, participant: RemoteParticipant,
    didSubscribeTrack publication: RemoteTrackPublication
  ) {
    session(of: participant)
    if !allows(publication, of: participant) {
      Task { await subscribe(publication, of: participant) }
    }
    sink.yield(.peers(snapshot(of: room)))
  }

  public func room(
    _ room: Room, participant: RemoteParticipant,
    didUnsubscribeTrack publication: RemoteTrackPublication
  ) {
    sink.yield(.peers(snapshot(of: room)))
  }

  public func room(_ room: Room, didStartReconnectWithMode reconnectMode: ReconnectMode) {
    sink.yield(.reconnecting)
  }

  public func room(_ room: Room, didCompleteReconnectWithMode reconnectMode: ReconnectMode) {
    let present = room.remoteParticipants.values.compactMap { $0.identity?.stringValue }
    sink.yield(.reconnected(present: present))
  }

  /// A frame of a remote participant cannot be opened: its key is missing or wrong.
  public func room(
    _ room: Room, trackPublication: TrackPublication, didUpdateE2EEState state: E2EEState
  ) {
    guard Self.isKeyFailure(state),
      let pid = room.remoteParticipants.values.first(where: {
        $0.trackPublications.keys.contains(trackPublication.sid)
      })?.identity?.stringValue
    else { return }
    sink.yield(.keyFailed(pid))
  }

  static func isKeyFailure(_ state: E2EEState) -> Bool {
    switch state {
    case .missing_key, .decryption_failed, .internal_error: true
    default: false
    }
  }

  public func room(_ room: Room, didDisconnectWithError error: LiveKitError?) {
    let closing = state.withLock { $0.closing }
    if !closing { sink.yield(.disconnected(failed: true)) }
  }

  public func room(
    _ room: Room, participant: RemoteParticipant?, didReceiveData data: Data,
    forTopic topic: String,
    encryptionType: EncryptionType
  ) {
    guard topic == "nyx", let participant, let pid = participant.identity?.stringValue else {
      return
    }
    session(of: participant)
    sink.yield(.data(from: pid, payload: data))
  }

  // MARK: - Helpers

  private func provider() -> (BaseKeyProvider, String)? {
    state.withLock { state in state.keys.map { ($0, state.ownPid) } }
  }

  /// True the first time `pid` is announced, so a participant already in the room when we connect
  /// is not announced again by the delegate.
  private func announce(_ pid: String) -> Bool {
    state.withLock { $0.announced.insert(pid).inserted }
  }

  /// Records the session of `participant`'s pid. A session that differs from the one recorded is a
  /// new participant under the same pid: the old one is reported gone and the new one joined, and
  /// nothing of it is received or opened until it proves itself.
  private func session(of participant: RemoteParticipant) {
    guard let pid = participant.identity?.stringValue, let sid = participant.sid?.stringValue
    else { return }
    let swapped = state.withLock { state -> Bool in
      guard let previous = state.sessions.updateValue(sid, forKey: pid), previous != sid else {
        return false
      }
      state.proven.remove(pid)
      return true
    }
    guard swapped else { return }
    overwriteKeys(of: pid)
    sink.yield(.peerLeft(pid))
    sink.yield(.peerJoined(pid))
    for case let publication as RemoteTrackPublication in participant.trackPublications.values {
      Task { await subscribe(publication, of: participant) }
    }
  }

  private func allows(_ publication: RemoteTrackPublication, of participant: RemoteParticipant)
    -> Bool
  {
    guard let pid = participant.identity?.stringValue else { return false }
    let proven = state.withLock { $0.proven.contains(pid) }
    return Self.mayReceive(
      encryption: publication.encryptionType, proven: proven,
      published: participant.trackPublications[publication.sid] != nil)
  }

  private func subscribe(_ publication: RemoteTrackPublication, of participant: RemoteParticipant)
    async
  {
    do {
      try await Self.settle(publication) { allows(publication, of: participant) }
    } catch {
      log.debug("Group call subscription change failed")
    }
  }

  private func snapshot(of room: Room) -> [GroupCallPeerSnapshot] {
    room.remoteParticipants.values.compactMap { participant in
      guard let pid = participant.identity?.stringValue else { return nil }
      return GroupCallPeerSnapshot(
        pid: pid, muted: !participant.isMicrophoneEnabled(), camera: participant.isCameraEnabled(),
        speaking: participant.isSpeaking, screen: participant.isScreenShareEnabled())
    }
  }

  /// Reads the first audio statistics of our own track. When they name a selected local candidate
  /// that is not a relay, the media is cut and the call fails. Without statistics inside the wait
  /// the ICE policy, which already allows relay candidates only, is what holds.
  private func checkRelay() async {
    for _ in 0..<Self.relayCheckSeconds {
      let room = state.withLock { $0.room }
      let track = room?.localParticipant.firstAudioPublication?.track
      if let candidate = track?.statistics?.localIceCandidate?.candidateType {
        if candidate != .relay {
          sink.yield(.relayCheckFailed)
          await disconnect()
        }
        return
      }
      try? await Task.sleep(for: .seconds(1))
    }
  }
}
