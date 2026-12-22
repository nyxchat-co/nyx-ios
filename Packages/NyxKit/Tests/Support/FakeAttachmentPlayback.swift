import AVFoundation
import NyxDesignSystem
import NyxDomain
import NyxProtocol

// The attachment players as the chat's voice notes and the viewer's videos drive them: the
// domain's `AttachmentPlaybackRepository`, which hands out an `AVPlayer` per call, and the design
// system's `AttachmentMediaPlayer` over it, which a test drives by hand as Android's tests drive a
// mocked `Player`.

/// An in-memory `AttachmentPlaybackRepository`: a fresh `AVPlayer` with no item per open, unless
/// `openError` is set, and every close recorded.
@MainActor
public final class FakeAttachmentPlaybackRepository: AttachmentPlaybackRepository {
  public enum Call: Hashable {
    case openPlayer(attachmentId: String, kind: AttachmentKind)
    case closePlayer(ObjectIdentifier)
  }

  /// Thrown by `openPlayer` when set: Android's `thenThrow(IllegalStateException("no row"))`.
  public var openError: (any Error)?

  public private(set) var calls: [Call] = []
  /// The players opened, in order.
  public private(set) var opened: [AVPlayer] = []
  /// The players closed, in order.
  public private(set) var closed: [AVPlayer] = []

  public init() {}

  public func openPlayer(attachmentId: String, kind: AttachmentKind) throws -> AVPlayer {
    calls.append(.openPlayer(attachmentId: attachmentId, kind: kind))
    if let openError { throw openError }
    let player = AVPlayer()
    opened.append(player)
    return player
  }

  public func closePlayer(_ player: AVPlayer) {
    calls.append(.closePlayer(ObjectIdentifier(player)))
    closed.append(player)
  }
}

/// An `AttachmentMediaPlayer` a test drives by hand: what it reports is set directly, what it is
/// asked is recorded in `events`, and its listeners are there to be told what the test makes
/// happen. Fresh, it is buffering at the start, not playing, as Android's tests stub a mocked
/// `Player`.
@MainActor
public final class FakeAttachmentMediaPlayer: AttachmentMediaPlayer {
  public enum Event: Hashable {
    case addListener
    case removeListener
    case prepare
    case play
    case pause
    case seek(toMs: Int64)
    case setSpeed(Float)

    /// The speed of a `setSpeed`.
    public var speed: Float? {
      if case .setSpeed(let speed) = self { return speed }
      return nil
    }

    /// The position of a `seek`.
    public var seekPosition: Int64? {
      if case .seek(let position) = self { return position }
      return nil
    }
  }

  public let player: AVPlayer
  public var playbackState: AttachmentPlayerState = .buffering
  public var isPlaying = false
  public var currentPositionMs: Int64 = 0
  public var durationMs: Int64?

  public private(set) var events: [Event] = []
  public private(set) var listeners: [any AttachmentMediaPlayerListener] = []

  public init(player: AVPlayer = AVPlayer()) {
    self.player = player
  }

  /// The one listener added, as Android's tests capture it.
  public var listener: (any AttachmentMediaPlayerListener)? { listeners.first }

  /// How many times `event` was asked.
  public func count(_ event: Event) -> Int {
    events.filter { $0 == event }.count
  }

  public func addListener(_ listener: any AttachmentMediaPlayerListener) {
    events.append(.addListener)
    listeners.append(listener)
  }

  public func removeListener(_ listener: any AttachmentMediaPlayerListener) {
    events.append(.removeListener)
    listeners.removeAll { $0 === listener }
  }

  public func prepare() { events.append(.prepare) }

  public func play() { events.append(.play) }

  public func pause() { events.append(.pause) }

  public func seek(toMs positionMs: Int64) { events.append(.seek(toMs: positionMs)) }

  public func setPlaybackSpeed(_ speed: Float) { events.append(.setSpeed(speed)) }
}
