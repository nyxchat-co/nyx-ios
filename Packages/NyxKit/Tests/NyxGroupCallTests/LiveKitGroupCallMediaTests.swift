import Foundation
import LiveKit
import NyxCallProtocol
import OSLog
import Testing

@testable import NyxGroupCall

@Suite struct LiveKitGroupCallMediaTests {
  @Test func theRoomEncryptsMediaOnlyAndNotTheDataChannel() {
    let options = LiveKitGroupCallMedia.roomOptions(
      keyProvider: BaseKeyProvider(options: KeyProviderOptions(sharedKey: false)))

    #expect(options.e2eeOptions != nil)
    #expect(options.encryptionOptions == nil)
  }

  @Test("a call leaves nothing of the SDK in the system log")
  func sdkIsSilent() async throws {
    let started = Date()
    let media = LiveKitGroupCallMedia()
    await media.prepare(callId: "call", pid: "me")

    await #expect(throws: (any Error).self) {
      try await media.connect(
        grant: GroupCallJoinGrant(
          sfuURL: "ws://127.0.0.1:1", token: "t",
          ice: IceServersGrant(servers: [], ttlSeconds: 600), ttlSeconds: 60))
    }

    let store = try OSLogStore(scope: .currentProcessIdentifier)
    let entries = try store.getEntries(
      at: store.position(date: started),
      matching: NSPredicate(format: "subsystem == %@", "io.livekit.sdk"))
    #expect(entries.map(\.composedMessage) == [])
  }

  /// A frame ending in the server's magic bytes skips decryption only when it is one of the fixed
  /// blank frames. libwebrtc logs this text when it drops any other, so a build without the check
  /// does not hold it.
  @Test("the linked WebRTC drops a server frame that is not a blank one")
  func webRTCChecksServerFrames() throws {
    let cryptor: AnyClass = try #require(NSClassFromString("LKRTCFrameCryptor"))
    let library = try #require(Bundle(for: cryptor).executableURL)
    let code = try Data(contentsOf: library, options: .mappedIfSafe)
    let check = Data("dropping frame with SIF trailer but unexpected payload".utf8)

    let found = code.range(of: check) != nil

    #expect(found, "no server frame check in \(library.lastPathComponent)")
  }

  @Test func everyKeyIndexOfALeaverIsOverwrittenSoItsFramesNoLongerOpen() async throws {
    let media = LiveKitGroupCallMedia()
    await media.prepare(callId: "call", pid: "me")
    let provider = try #require(media.keyProvider)
    let key = Data(repeating: 7, count: 32)
    for index in [0, 5, 15] { await media.setKey(key, of: "leaver", at: index) }
    await media.setKey(key, of: "stays", at: 0)
    let leaverBefore = try [0, 5, 15].map {
      try #require(provider.exportKey(participantId: "leaver", index: Int32($0)))
    }
    let staysBefore = try #require(provider.exportKey(participantId: "stays", index: 0))

    await media.dropKeys(of: "leaver")

    for (index, before) in zip([0, 5, 15], leaverBefore) {
      #expect(provider.exportKey(participantId: "leaver", index: Int32(index)) != before)
    }
    #expect(provider.exportKey(participantId: "stays", index: 0) == staysBefore)
  }

  @Test(
    "only a published GCM track of a proven pid is received",
    arguments: [
      (EncryptionType.gcm, true, true, true), (.gcm, false, true, false),
      (.none, true, true, false), (.none, false, true, false), (.custom, true, true, false),
      (.gcm, true, false, false),
    ])
  func receives(encryption: EncryptionType, proven: Bool, published: Bool, received: Bool) {
    let may = LiveKitGroupCallMedia.mayReceive(
      encryption: encryption, proven: proven, published: published)

    #expect(may == received)
  }

  @Test(
    "a tile draws only a camera or screen the rule allows, unmuted and subscribed",
    arguments: [Track.Source.camera, .screenShareVideo],
    [
      TileCase(encryption: .none, shown: false),
      TileCase(proven: false, shown: false),
      TileCase(muted: true, shown: false),
      TileCase(subscribed: false, shown: false),
      TileCase(shown: true),
    ])
  func tiles(source: Track.Source, tile: TileCase) {
    let publication = FakePublication(
      source: source, encryption: tile.encryption, muted: tile.muted,
      subscribed: tile.subscribed)

    let drawn = LiveKitGroupCallMedia.shown(source, of: [publication], proven: tile.proven)

    #expect((drawn != nil) == tile.shown)
  }

  @Test("the camera and screen a tile is given come through the rule")
  func videoGoesThroughTheRule() async {
    let media = LiveKitGroupCallMedia()
    let track = await LocalVideoTrack.createBufferTrack()
    media.videoPublications = { pid in
      [Track.Source.camera, .screenShareVideo].map {
        FakePublication(source: $0, encryption: pid == "open" ? .none : .gcm, track: track)
      }
    }

    await media.setProven(["member", "open"])

    #expect(media.cameraTrack(of: "member") != nil)
    #expect(media.screenTrack(of: "member") != nil)
    for pid in ["open", "stranger"] {
      #expect(media.cameraTrack(of: pid) == nil)
      #expect(media.screenTrack(of: pid) == nil)
    }
  }

  @Test(
    "a track that may not be received is stopped before it is unsubscribed",
    arguments: [false, true])
  func stopsFirst(unsubscribeFails: Bool) async {
    let publication = FakePublication(unsubscribeFails: unsubscribeFails)

    try? await LiveKitGroupCallMedia.settle(publication) { false }

    #expect(publication.calls == ["stop", "unsubscribe"])
  }

  @Test func aTrackWhoseProofComesBackIsStartedAgain() async throws {
    let publication = FakePublication()

    try await LiveKitGroupCallMedia.settle(publication) { true }

    #expect(publication.calls == ["subscribe", "start"])
  }

  @Test(
    "a proof that changes while the room is asked is applied too",
    arguments: [
      (true, false, ["subscribe", "start", "stop", "unsubscribe"]),
      (false, false, ["stop", "unsubscribe", "subscribe", "start"]),
      (false, true, ["stop", "unsubscribe", "subscribe", "start"]),
    ])
  func followsAChangedProof(proven: Bool, unsubscribeFails: Bool, calls: [String]) async throws {
    let publication = FakePublication(unsubscribeFails: unsubscribeFails)
    publication.proven = proven
    publication.changesProofOnce = true

    try? await LiveKitGroupCallMedia.settle(publication) { publication.proven }

    #expect(publication.calls == calls)
  }

  @Test func theTrackStartedIsStoppedWhenThePublicationLetsGoOfIt() async throws {
    let publication = FakePublication()
    publication.proven = true
    publication.withdrawsAtStart = true

    try await LiveKitGroupCallMedia.settle(publication) { publication.proven }

    #expect(publication.calls == ["subscribe", "start", "stop", "unsubscribe"])
  }

  @Test(
    "only a missing, wrong or broken key is a failure of the key",
    arguments: [
      (E2EEState.new, false), (.ok, false), (.key_ratcheted, false), (.missing_key, true),
      (.encryption_failed, false), (.decryption_failed, true), (.internal_error, true),
    ])
  func keyFailures(state: E2EEState, failure: Bool) {
    #expect(LiveKitGroupCallMedia.isKeyFailure(state) == failure)
  }
}

struct TileCase: Sendable {
  var encryption = EncryptionType.gcm
  var proven = true
  var muted = false
  var subscribed = true
  let shown: Bool
}

/// A publication and its track in one, recording what is asked of them.
private final class FakePublication: GroupCallPublication, GroupCallTrack, @unchecked Sendable {
  let source: Track.Source
  let encryptionType: EncryptionType
  let isMuted: Bool
  let isSubscribed: Bool
  var media: (any GroupCallTrack)? { released ? nil : track ?? self }
  private let track: (any GroupCallTrack)?
  private var released = false
  private var stopped = false
  /// The proof is withdrawn as the track starts, and the publication lets go of the track.
  var withdrawsAtStart = false
  private(set) var calls: [String] = []
  var proven = false
  /// The proof flips at the first subscription change, as one that lands during it.
  var changesProofOnce = false
  private let unsubscribeFails: Bool

  init(
    source: Track.Source = .microphone, encryption: EncryptionType = .gcm,
    muted: Bool = false, subscribed: Bool = true, track: (any GroupCallTrack)? = nil,
    unsubscribeFails: Bool = false
  ) {
    self.source = source
    encryptionType = encryption
    isMuted = muted
    isSubscribed = subscribed
    self.track = track
    self.unsubscribeFails = unsubscribeFails
  }

  func set(subscribed: Bool) async throws {
    calls.append(subscribed ? "subscribe" : "unsubscribe")
    if changesProofOnce {
      changesProofOnce = false
      proven.toggle()
    }
    if !subscribed, unsubscribeFails { throw CancellationError() }
  }

  func start() async throws {
    calls.append("start")
    stopped = false
    if withdrawsAtStart {
      proven = false
      released = true
    }
  }

  /// A stopped track ignores a second stop, as the SDK's does.
  func stop() async throws {
    guard !stopped else { return }
    stopped = true
    calls.append("stop")
  }
}
