import AVFoundation
import NyxDomain
import NyxFoundation
import NyxProtocol

/// Where a voice note or a video stands, for the control that drives it: nyx-android's
/// `PlaybackUi`.
public struct PlaybackUi: Sendable, Hashable {
  /// The item playing, paused or ended.
  public var attachmentId: String
  /// Whether sound is coming out right now.
  public var isPlaying: Bool
  /// How far in it is.
  public var positionMs: Int64
  /// How long it is: the descriptor's value until the player knows better.
  public var durationMs: Int64
  /// The rate it plays at, in media time: `positionMs` and `durationMs` do not scale with it.
  public var speed: Float

  public init(
    attachmentId: String, isPlaying: Bool, positionMs: Int64, durationMs: Int64, speed: Float = 1
  ) {
    self.attachmentId = attachmentId
    self.isPlaying = isPlaying
    self.positionMs = positionMs
    self.durationMs = durationMs
    self.speed = speed
  }

  /// 0 to 1 of the way through, for a progress track.
  public var progress: Float {
    unitFraction(Float(positionMs), over: Float(durationMs))
  }
}

/// Where a player is: Media3's `Player.STATE_*`, which the control reads as it ticks.
public enum AttachmentPlayerState: Sendable, Hashable {
  /// No item: never prepared, or released, as the app lock releases every player.
  case idle
  /// Loading, or waiting for more of the item.
  case buffering
  /// Able to play from where it is.
  case ready
  /// Played to the end.
  case ended
}

/// What a player tells the control that drives it: Media3's `Player.Listener`, as far as the
/// control listens.
@MainActor
public protocol AttachmentMediaPlayerListener: AnyObject {
  /// Sound started or stopped coming out.
  func onIsPlayingChanged(_ isPlaying: Bool)
  /// The player moved to `state`.
  func onPlaybackStateChanged(_ state: AttachmentPlayerState)
  /// The player failed; `codeName` names the failure and nothing else, so it may be logged.
  func onPlayerError(_ codeName: String)
}

/// One open player of a video or a voice note, as the control drives it: the part of Media3's
/// `Player` the control uses, over the `AVPlayer` the domain's `OpenAttachmentPlayerUseCase` opens.
/// `AVAttachmentMediaPlayer` is the one over a real `AVPlayer`; tests drive a fake.
@MainActor
public protocol AttachmentMediaPlayer: AnyObject {
  /// The player the use case opened: what `CloseAttachmentPlayerUseCase` closes and a video's
  /// layer shows.
  var player: AVPlayer { get }
  var playbackState: AttachmentPlayerState { get }
  /// Whether sound is coming out right now.
  var isPlaying: Bool { get }
  /// How far in it is.
  var currentPositionMs: Int64 { get }
  /// How long the item is, once the player knows; nil before.
  var durationMs: Int64? { get }
  func addListener(_ listener: any AttachmentMediaPlayerListener)
  func removeListener(_ listener: any AttachmentMediaPlayerListener)
  /// Starts loading the item.
  func prepare()
  func play()
  func pause()
  func seek(toMs positionMs: Int64)
  /// The rate it plays at, 1 for normal speed: kept while it is paused, and used by the next
  /// `play()`.
  func setPlaybackSpeed(_ speed: Float)
}

/// `AttachmentMediaPlayer` over an `AVPlayer`: its time control status is whether it plays, its
/// item's status and the end of the item are where it is, and a player without an item, as the
/// app lock leaves one it released, is idle. The player's observations arrive on the main actor.
///
/// A state is told when it differs from the one told last, from the item's status and from the
/// time control status alike: an item that turns ready while the player waits to play is buffering
/// until the wait ends, and that move to ready is told as Media3's `STATE_READY` is.
@MainActor
public final class AVAttachmentMediaPlayer: AttachmentMediaPlayer {
  public let player: AVPlayer

  private var listeners: [ObjectIdentifier: any AttachmentMediaPlayerListener] = [:]
  private var observations: [NSKeyValueObservation] = []
  private var endObserver: (any NSObjectProtocol)?
  private var hasEnded = false
  private var wasPlaying = false
  /// The state the listeners were told last; nil until they were told one.
  private var toldState: AttachmentPlayerState?

  public init(player: AVPlayer) {
    self.player = player
  }

  public var playbackState: AttachmentPlayerState {
    guard let item = player.currentItem, item.status != .failed else { return .idle }
    if hasEnded { return .ended }
    switch item.status {
    case .readyToPlay:
      return player.timeControlStatus == .waitingToPlayAtSpecifiedRate ? .buffering : .ready
    default: return .buffering
    }
  }

  public var isPlaying: Bool { player.timeControlStatus == .playing }

  public var currentPositionMs: Int64 { milliseconds(player.currentTime()) ?? 0 }

  public var durationMs: Int64? {
    guard let duration = player.currentItem?.duration, let ms = milliseconds(duration), ms > 0
    else { return nil }
    return ms
  }

  public func addListener(_ listener: any AttachmentMediaPlayerListener) {
    listeners[ObjectIdentifier(listener)] = listener
    if observations.isEmpty { observe() }
  }

  public func removeListener(_ listener: any AttachmentMediaPlayerListener) {
    listeners[ObjectIdentifier(listener)] = nil
    if listeners.isEmpty { stopObserving() }
  }

  public func prepare() {
    // An `AVPlayer` loads its item as soon as it has one; nothing to start
  }

  public func play() {
    hasEnded = false
    player.play()
  }

  public func pause() {
    player.pause()
  }

  public func seek(toMs positionMs: Int64) {
    hasEnded = false
    player.seek(to: CMTime(value: positionMs, timescale: 1_000))
  }

  /// `defaultRate` is the rate `play()` starts at; `rate` is set only while the player moves,
  /// because a rate above 0 starts playback and a paused note must stay paused.
  public func setPlaybackSpeed(_ speed: Float) {
    player.defaultRate = speed
    if player.rate != 0 { player.rate = speed }
  }

  private func observe() {
    observations = [
      player.observe(\.timeControlStatus) { [weak self] _, _ in
        Task { @MainActor in self?.timeControlChanged() }
      },
      player.observe(\.currentItem?.status) { [weak self] _, _ in
        Task { @MainActor in self?.itemStatusChanged() }
      },
    ]
    endObserver = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
    ) { [weak self] notification in
      // The item's identity alone crosses over: the item itself is not sendable
      let ended = (notification.object as AnyObject?).map(ObjectIdentifier.init)
      MainActor.assumeIsolated {
        guard let self, let current = self.player.currentItem, ended == ObjectIdentifier(current)
        else { return }
        self.hasEnded = true
        self.toldState = .ended
        self.notify { $0.onPlaybackStateChanged(.ended) }
      }
    }
  }

  private func stopObserving() {
    for observation in observations { observation.invalidate() }
    observations = []
    if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    endObserver = nil
    toldState = nil
  }

  private func timeControlChanged() {
    tellStateIfChanged()
    let playing = isPlaying
    guard playing != wasPlaying else { return }
    wasPlaying = playing
    notify { $0.onIsPlayingChanged(playing) }
  }

  private func tellStateIfChanged() {
    guard player.currentItem?.status != .failed else { return }
    let state = playbackState
    guard state != toldState else { return }
    toldState = state
    notify { $0.onPlaybackStateChanged(state) }
  }

  private func itemStatusChanged() {
    guard let item = player.currentItem else { return }
    if item.status == .failed {
      // The code alone: the error's text can carry the resource loader's reason
      let code = (item.error as NSError?)?.code ?? 0
      notify { $0.onPlayerError("AVError(\(code))") }
    } else {
      tellStateIfChanged()
    }
  }

  private func notify(_ event: (any AttachmentMediaPlayerListener) -> Void) {
    for listener in Array(listeners.values) { event(listener) }
  }

  private func milliseconds(_ time: CMTime) -> Int64? {
    guard time.isNumeric else { return nil }
    let seconds = CMTimeGetSeconds(time)
    guard seconds.isFinite else { return nil }
    return Int64((seconds * 1_000).rounded())
  }
}

/// Drives the one player a screen has open (`docs/protocols/attachments.md`, "On the device"):
/// nyx-android's `AttachmentPlaybackController`. It opens the player on the first tap, prepares and
/// plays it, pauses and resumes it on the next taps, publishes its position while it plays, and
/// closes it when the screen leaves or another item is tapped. One item plays at a time: tapping a
/// second voice note closes the first. A note that plays to its end is reported through `onEnded`,
/// once the control shows it back at the start.
///
/// The app lock releases every player under the screen and tells no listener, so the
/// control reads the player's state as it ticks and, when it finds the player idle again, treats
/// it as gone: the published state clears, and the next tap opens a fresh player rather than
/// poking a released one. A player that errors is closed the same way, and the screen is told once
/// through `onFailure`.
///
/// Every call runs on the main actor; the progress loop is a job of `scope`, the screen's view
/// model, and sleeps on `clock`.
@MainActor
public final class AttachmentPlaybackController {
  /// The open player, for a video layer to attach to; nil while nothing is open.
  public private(set) var player: (any AttachmentMediaPlayer)?

  private weak var scope: BaseViewModel?
  private let openPlayer:
    @MainActor (_ attachmentId: String, _ kind: AttachmentKind) throws -> any AttachmentMediaPlayer
  private let closePlayer: @MainActor (any AttachmentMediaPlayer) -> Void
  private let onPlayback: @MainActor (PlaybackUi?) -> Void
  private let onFailure: @MainActor () -> Void
  private let onEnded: @MainActor (_ attachmentId: String) -> Void
  private let clock: any Clock<Duration>
  private let progressInterval: Duration
  private let log = NyxLog(.attachments)

  private var attachmentId: String?
  private var durationMs: Int64 = 0

  /// A seek asked for before the player knew its length, as a fraction. It lands on the first
  /// `.ready`, against the length the player reports: the descriptor's is the sender's claim,
  /// and a note that is not prepared yet cannot be moved.
  private var pendingFraction: Float?

  /// The rate voice notes play at, kept here rather than on a player: it outlives each player,
  /// so the next note starts at the speed the last one was left at. It starts at `storedSpeed`,
  /// the one the user chose in an earlier session; a value this build has no step for (a stale or
  /// damaged setting) falls back to the first.
  private var speed: Float
  private let onSpeedChosen: @MainActor (Float) -> Void
  private var progressJob: Task<Void, Never>?
  private lazy var listener = Listener(controller: self)

  /// - Parameters:
  ///   - scope: the view model whose job the progress loop is, as Android's `viewModelScope`.
  ///   - openPlayer: opens the item's player, through `OpenAttachmentPlayerUseCase`.
  ///   - closePlayer: closes a player it opened, through `CloseAttachmentPlayerUseCase`.
  ///   - onPlayback: where the item stands, or nil once nothing is open.
  ///   - onFailure: the item could not be opened, or its player failed.
  ///   - progressInterval: how often the position moves on screen while something plays.
  ///   - storedSpeed: the speed the user chose in an earlier session, if any.
  ///   - onSpeedChosen: the speed the user just chose, to be remembered.
  ///   - onEnded: the item played to its end.
  public init(
    scope: BaseViewModel,
    openPlayer:
      @escaping @MainActor (_ attachmentId: String, _ kind: AttachmentKind) throws ->
      any AttachmentMediaPlayer,
    closePlayer: @escaping @MainActor (any AttachmentMediaPlayer) -> Void,
    onPlayback: @escaping @MainActor (PlaybackUi?) -> Void,
    onFailure: @escaping @MainActor () -> Void,
    clock: any Clock<Duration> = ContinuousClock(),
    progressInterval: Duration = .milliseconds(250),
    storedSpeed: Float? = nil,
    onSpeedChosen: @escaping @MainActor (Float) -> Void = { _ in },
    onEnded: @escaping @MainActor (_ attachmentId: String) -> Void = { _ in }
  ) {
    self.scope = scope
    self.openPlayer = openPlayer
    self.closePlayer = closePlayer
    self.onPlayback = onPlayback
    self.onFailure = onFailure
    self.clock = clock
    self.progressInterval = progressInterval
    self.speed = storedSpeed.flatMap { Self.speeds.contains($0) ? $0 : nil } ?? Self.speeds[0]
    self.onSpeedChosen = onSpeedChosen
    self.onEnded = onEnded
  }

  /// The steps the speed cycles through: 1x, 1.5x, 2x.
  static let speeds: [Float] = [1, 1.5, 2]

  /// Plays `attachmentId`, or pauses it when it is the one playing, or resumes it when it is the
  /// one paused. Any other open player is closed first. `durationMs` is the descriptor's length,
  /// shown until the player reports its own.
  public func toggle(attachmentId: String, kind: AttachmentKind, durationMs: Int64?) {
    if let current = player, self.attachmentId == attachmentId, current.playbackState != .idle {
      if current.isPlaying {
        current.pause()
      } else {
        if current.playbackState == .ended { current.seek(toMs: 0) }
        current.play()
      }
      return
    }
    open(attachmentId, kind, durationMs, startFraction: 0)
  }

  /// Moves `attachmentId` to `fraction` (0 to 1) of its length. The one that is open keeps
  /// playing or staying paused as it was; any other is opened and plays from there, as the chat
  /// apps do. `durationMs` is the descriptor's length, which a note that is not open yet is
  /// measured by.
  public func seekTo(
    attachmentId: String, kind: AttachmentKind, durationMs: Int64?, fraction: Float
  ) {
    if let current = player, self.attachmentId == attachmentId, current.playbackState != .idle {
      if let known = current.durationMs, known > 0 {
        self.durationMs = known
        pendingFraction = nil
        current.seek(toMs: Self.positionAt(fraction, known))
      } else {
        // Not prepared yet: it lands when the player knows how long the note is
        pendingFraction = min(max(fraction, 0), 1)
      }
      publish()
      return
    }
    open(attachmentId, kind, durationMs, startFraction: fraction)
  }

  /// Steps the speed 1x, 1.5x, 2x and back, on the open player and on every one opened after it,
  /// and reports it to be remembered.
  public func cycleSpeed() {
    let next = ((Self.speeds.firstIndex(of: speed) ?? 0) + 1) % Self.speeds.count
    speed = Self.speeds[next]
    player?.setPlaybackSpeed(speed)
    onSpeedChosen(speed)
    publish()
  }

  /// Short of the very end, so a release there plays out the last moment instead of ending and
  /// rewinding to the start.
  static func positionAt(_ fraction: Float, _ totalMs: Int64) -> Int64 {
    let position = Int64(Double(min(max(fraction, 0), 1)) * Double(totalMs))
    return min(position, max(totalMs - 1, 0))
  }

  private func open(
    _ attachmentId: String, _ kind: AttachmentKind, _ durationMs: Int64?, startFraction: Float
  ) {
    stop()
    let opened: any AttachmentMediaPlayer
    do {
      opened = try openPlayer(attachmentId, kind)
    } catch {
      // The type only: the error's text can name the item
      log.warning("Player not opened: \(errorTypeName(error))")
      onFailure()
      return
    }
    player = opened
    self.attachmentId = attachmentId
    self.durationMs = durationMs ?? 0
    opened.addListener(listener)
    opened.setPlaybackSpeed(speed)
    pendingFraction = startFraction > 0 ? startFraction : nil
    opened.prepare()
    opened.play()
    publish()
  }

  /// Closes the open player when it is `attachmentId`'s; one playing something else is left
  /// alone.
  public func stopIfOpen(_ attachmentId: String) {
    if self.attachmentId == attachmentId { stop() }
  }

  /// Closes the open player, if any, and clears the published state.
  public func stop() {
    stopProgress()
    pendingFraction = nil
    guard let current = player else { return }
    player = nil
    attachmentId = nil
    current.removeListener(listener)
    closePlayer(current)
    onPlayback(nil)
  }

  fileprivate func isPlayingChanged(_ isPlaying: Bool) {
    if isPlaying {
      // Sound is coming out, so the player has the item: a seek held for its length lands now,
      // should the player not have told `.ready`
      if let current = player, let known = current.durationMs, known > 0 {
        durationMs = known
        landPendingSeek(on: current)
      }
      startProgress()
    } else {
      stopProgress()
    }
    publish()
  }

  fileprivate func playbackStateChanged(_ state: AttachmentPlayerState) {
    guard let current = player else { return }
    switch state {
    case .ready:
      if let known = current.durationMs, known > 0 { durationMs = known }
      landPendingSeek(on: current)
    // Back to the start, paused, so the next tap plays it again from there
    case .ended:
      current.pause()
      current.seek(toMs: 0)
      publish()
      if let attachmentId { onEnded(attachmentId) }
      return
    default: break
    }
    publish()
  }

  /// Moves `current` to the seek that was held, against the length known now.
  private func landPendingSeek(on current: any AttachmentMediaPlayer) {
    guard let fraction = pendingFraction else { return }
    pendingFraction = nil
    if durationMs > 0 { current.seek(toMs: Self.positionAt(fraction, durationMs)) }
  }

  fileprivate func playerFailed(_ codeName: String) {
    // The code name only: never the item or its file
    log.warning("Playback failed: \(codeName)")
    stop()
    onFailure()
  }

  /// Publishes the position every `progressInterval` while the player plays. A player that
  /// stopped playing on its own, the lock's release included, ends the loop with one last
  /// publish, so the control shows it paused or gone.
  private func startProgress() {
    stopProgress()
    progressJob = scope?.launchWithErrorHandling { [weak self] in
      while !Task.isCancelled {
        guard let self, let current = self.player else { break }
        if current.playbackState == .idle {
          // Released under us, or failed: nothing to drive any more
          self.stop()
          break
        }
        self.publish()
        if !current.isPlaying { break }
        try await self.clock.sleep(for: self.progressInterval)
      }
    }
  }

  private func stopProgress() {
    progressJob?.cancel()
    progressJob = nil
  }

  private func publish() {
    guard let current = player, let attachmentId else { return }
    onPlayback(
      PlaybackUi(
        attachmentId: attachmentId,
        isPlaying: current.isPlaying,
        positionMs: max(current.currentPositionMs, 0),
        durationMs: durationMs,
        speed: speed))
  }

  /// The controller's listener, held apart so a player does not keep the controller.
  private final class Listener: AttachmentMediaPlayerListener {
    weak var controller: AttachmentPlaybackController?

    init(controller: AttachmentPlaybackController) {
      self.controller = controller
    }

    func onIsPlayingChanged(_ isPlaying: Bool) { controller?.isPlayingChanged(isPlaying) }

    func onPlaybackStateChanged(_ state: AttachmentPlayerState) {
      controller?.playbackStateChanged(state)
    }

    func onPlayerError(_ codeName: String) { controller?.playerFailed(codeName) }
  }
}
