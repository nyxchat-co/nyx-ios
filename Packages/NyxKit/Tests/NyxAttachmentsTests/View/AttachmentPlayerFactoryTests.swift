import AVFoundation
import Foundation
import MediaPlayer
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxAttachments

/// `AttachmentPlayerFactory` and `AttachmentPlayers` (`docs/protocols/attachments.md`, "On the
/// device"), on real `AVPlayer`s: an audio session for playback, a pause when the audio output goes
/// away, playback on this device only, an asset of the item's `nyx-attachment:` URL read through
/// the blob loader, no now-playing information, and the registry that pauses and releases every
/// player at the app lock. The port of nyx-android's `AttachmentPlayerFactoryTest`; its renderer
/// and media-session classpath cases have iOS counterparts here (docs/parity.md, Attachments). One
/// case plays a real MP4 through `BlobResourceLoader` and `BlobDataSource`.
@MainActor
@Suite("AttachmentPlayerFactory", .timeLimit(.minutes(1)))
final class AttachmentPlayerFactoryTests {
  private static let item = "item-1"

  private let folder = TemporaryFolder()
  private let fake: FakeViewStore
  private let players = AttachmentPlayers()
  private let session = FakeAudioSession(category: .soloAmbient, mode: .default, options: [])
  private let notifications = NotificationCenter()

  init() {
    fake = FakeViewStore(folder.url.appending(path: "no_backup", directoryHint: .isDirectory))
  }

  private func factory() -> AttachmentPlayerFactory {
    let store = fake.store
    return AttachmentPlayerFactory(
      resourceLoaders: { attachmentId in
        BlobResourceLoader {
          BlobDataSource(
            attachmentId: attachmentId, store: store, cipher: BlobCipher(), clock: { 0 },
            sleep: { _ in try await awaitCancellation() })
        }
      },
      players: players, audioSession: session, notifications: notifications)
  }

  @Test(
    "a voice note plays as speech and a video as a movie, both for media use and not capturable by other apps"
  )
  func audioSession() throws {
    _ = try factory().create(Self.item, kind: .voice)
    #expect(session.setting == FakeAudioSession.Setting(.playback, .spokenAudio, []))

    _ = try factory().create("item-2", kind: .video)
    #expect(session.setting == FakeAudioSession.Setting(.playback, .moviePlayback, []))
    players.releaseAll()
  }

  @Test("a player leaves the audio session to a call that holds it")
  func callKeepsTheSession() throws {
    CallAudioOwnership.set(held: true)
    defer { CallAudioOwnership.set(held: false) }

    _ = try factory().create(Self.item, kind: .voice)

    #expect(session.setting == FakeAudioSession.Setting(.soloAmbient, .default, []))
    players.releaseAll()
  }

  @Test("a player holds its item's media item and no metadata")
  func mediaItem() throws {
    let player = try factory().create(Self.item, kind: .video)

    let asset = try #require(player.currentItem?.asset as? AVURLAsset)
    #expect(asset.url == BlobDataSource.uriFor(Self.item))
    #expect(asset.url.absoluteString == "nyx-attachment:item-1")
    #expect(asset.resourceLoader.delegate is BlobResourceLoader)
    #expect(MPNowPlayingInfoCenter.default().nowPlayingInfo == nil)
    players.releaseAll()
  }

  @Test("a player plays on this device only and picks no media selection by itself")
  func deviceOnly() throws {
    let player = try factory().create(Self.item, kind: .video)

    #expect(!player.allowsExternalPlayback)
    #expect(!player.appliesMediaSelectionCriteriaAutomatically)
    players.releaseAll()
  }

  @Test("audio becoming noisy pauses playback")
  func noisyPauses() async throws {
    // Given - a voice note that is playing
    let player = try factory().create(Self.item, kind: .voice)
    player.play()
    #expect(player.rate != 0)

    // When - the headphones come out
    notifications.post(
      name: AVAudioSession.routeChangeNotification, object: nil,
      userInfo: [
        AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable
          .rawValue
      ])

    // Then
    #expect(await waitUntil { player.rate == 0 })
    players.releaseAll()
  }

  @Test("the registry pauses and releases every player it holds")
  func releaseAll() throws {
    // Given - two players, playing
    let voice = try factory().create(Self.item, kind: .voice)
    let video = try factory().create("item-2", kind: .video)
    voice.play()
    video.play()
    #expect(players.count == 2)

    // When
    players.releaseAll()

    // Then
    for player in [voice, video] {
      #expect(player.rate == 0)
      #expect(player.currentItem == nil)
    }
    #expect(players.count == 0)
  }

  @Test("a player its screen releases leaves the registry")
  func screenReleases() throws {
    let player = try factory().create(Self.item, kind: .voice)

    players.release(player)

    #expect(player.currentItem == nil)
    #expect(players.count == 0)
  }

  @Test("a screen that outlives the lock finds its player released and releases nothing twice")
  func screenOutlivesLock() throws {
    let player = try factory().create(Self.item, kind: .voice)
    players.releaseAll()
    #expect(player.currentItem == nil)

    // The screen's own close, after the lock: left alone, and no failure
    players.release(player)

    #expect(players.count == 0)
  }

  @Test("the playback port opens through the factory and closes through the registry")
  func playbackPort() throws {
    let port = AttachmentPlaybackRepositoryImpl(factory: factory(), players: players)

    let player = try port.openPlayer(attachmentId: Self.item, kind: .video)
    #expect(players.count == 1)

    port.closePlayer(player)

    #expect(player.currentItem == nil)
    #expect(players.count == 0)
  }

  @Test("images and files get no player")
  func noPlayer() {
    for kind in [AttachmentKind.image, .file] {
      #expect(throws: UnplayableKindError(), "\(kind)") {
        try self.factory().create(Self.item, kind: kind)
      }
    }
    #expect(players.count == 0)
  }

  @Test("nothing publishes now-playing information")
  func noNowPlaying() throws {
    let player = try factory().create(Self.item, kind: .voice)
    player.play()

    #expect(MPNowPlayingInfoCenter.default().nowPlayingInfo == nil)
    players.releaseAll()
  }

  @Test("a stored video plays through the blob loader, decrypted as it reads")
  func playsStoredVideo() async throws {
    // Given - a one-second MP4, sealed as a received video
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let movie = folder.url.appending(path: "movie.mp4")
    try await TestMedia.write(movie, width: 64, height: 48, frames: 30, fps: 30)
    try fake.putItem(
      Self.item, [UInt8](try Data(contentsOf: movie)), kind: .video, mediaType: "video/mp4")
    let player = try factory().create(Self.item, kind: .video)
    let asset = try #require(player.currentItem?.asset)

    // When
    let duration = try await asset.load(.duration)
    let tracks = try await asset.loadTracks(withMediaType: .video)

    // Then
    #expect(abs(duration.seconds - 1) < 0.1, "\(duration.seconds)")
    #expect(tracks.count == 1)
    players.releaseAll()
  }
}
