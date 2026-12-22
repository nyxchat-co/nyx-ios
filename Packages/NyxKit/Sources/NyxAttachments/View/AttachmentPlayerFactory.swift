import AVFoundation
import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxProtocol

/// A kind that has no player: an image or a file. Kotlin's `IllegalArgumentException("Only a
/// video or a voice note plays")`.
public struct UnplayableKindError: Error, Equatable, Sendable, CustomStringConvertible {
  public init() {}

  public var description: String { "Only a video or a voice note plays" }
}

/// Builds the `AVPlayer` of one video or voice note (`docs/protocols/attachments.md`, "On the
/// device").
///
/// - it reads the item through `BlobResourceLoader` over `BlobDataSource`, decrypting as it plays,
///   and through nothing else: its asset is `nyx-attachment:<id>`, a scheme only the loader serves,
///   so no cache and no network. The data source goes by the item's row, not by the kind given
///   here: it opens only a video or a voice note whose first bytes sniff as the MP4 the row
///   claims, and a voice note only once it is whole;
/// - its audio is for playback, spoken audio for a voice note and a movie's for a video
///   (`AVAudioSession` category `.playback`, mode `.spokenAudio` or `.moviePlayback`), which
///   interrupts other apps' audio when it plays; the session is let go of, so they may resume, once
///   no player is held;
/// - it pauses when the audio output goes away (headphones unplugged:
///   `AVAudioSession.RouteChangeReason.oldDeviceUnavailable`);
/// - it plays on this device only (`allowsExternalPlayback` off) and picks no media selection by
///   itself, and nothing here publishes now-playing information, so nothing appears on the lock
///   screen or reaches a car or a headset.
///
/// Every player it builds is held by `AttachmentPlayers` until it is released, which the app lock
/// does for those still held. Main actor only.
@MainActor
public final class AttachmentPlayerFactory {
  private let resourceLoaders: (String) -> BlobResourceLoader
  private let players: AttachmentPlayers
  private let audioSession: any VoiceAudioSession
  private let notifications: NotificationCenter
  private let log = NyxLog(.attachments)

  /// The app's factory, reading items through `store`.
  public convenience init(
    store: AttachmentViewStore, players: AttachmentPlayers, cipher: BlobCipher = BlobCipher()
  ) {
    let origin = ContinuousClock.now
    self.init(
      resourceLoaders: { attachmentId in
        BlobResourceLoader {
          BlobDataSource(
            attachmentId: attachmentId, store: store, cipher: cipher,
            clock: { origin.duration(to: .now).wholeMilliseconds },
            sleep: { try await Task.sleep(for: .milliseconds($0)) })
        }
      },
      players: players, audioSession: AVAudioSession.sharedInstance(), notifications: .default)
  }

  init(
    resourceLoaders: @escaping (String) -> BlobResourceLoader,
    players: AttachmentPlayers,
    audioSession: any VoiceAudioSession,
    notifications: NotificationCenter
  ) {
    self.resourceLoaders = resourceLoaders
    self.players = players
    self.audioSession = audioSession
    self.notifications = notifications
  }

  /// A player of `attachmentId`, an item of `kind` `video` or `voice`, with its item set and
  /// nothing playing yet. `kind` chooses the audio session's mode.
  ///
  /// - Throws: `UnplayableKindError` for any other kind.
  func create(_ attachmentId: String, kind: AttachmentKind) throws -> AVPlayer {
    guard kind == .video || kind == .voice else { throw UnplayableKindError() }
    // A call owns the session while it holds it: playback goes along in the call's mode
    if !CallAudioOwnership.isHeld {
      do {
        try audioSession.setCategory(
          .playback, mode: kind == .voice ? .spokenAudio : .moviePlayback, options: [])
      } catch {
        log.warning("Audio session not set for playback: \(errorTypeName(error))")
      }
    }

    let loader = resourceLoaders(attachmentId)
    let asset = AVURLAsset(url: BlobDataSource.uriFor(attachmentId))
    asset.resourceLoader.setDelegate(loader, queue: loader.queue)
    let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
    player.allowsExternalPlayback = false
    player.appliesMediaSelectionCriteriaAutomatically = false

    let routeChanges = notifications.addObserver(
      forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
    ) { [weak player] notification in
      let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
      guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
      MainActor.assumeIsolated { player?.pause() }
    }
    let notifications = notifications
    let audioSession = audioSession
    let log = log
    players.register(player) { [weak players] in
      loader.invalidate()
      notifications.removeObserver(routeChanges)
      guard let players, players.count == 0, !CallAudioOwnership.isHeld else { return }
      do {
        try audioSession.setActive(false, options: .notifyOthersOnDeactivation)
      } catch {
        log.warning("Audio session not let go of: \(errorTypeName(error))")
      }
    }
    return player
  }
}
