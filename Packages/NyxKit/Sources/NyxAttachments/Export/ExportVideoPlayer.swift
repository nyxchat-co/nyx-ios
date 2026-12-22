import AVFoundation
import AVKit
import Foundation
import NyxDomain
import UIKit

/// What the system player of one hand-off shows: its one copy, while `ExportDirectory` serves it.
@MainActor
public struct VideoPlayerRequest {
  let source: ExportItemSource

  /// The copy, while this process tracks it and it is within its 10 minutes; nil otherwise.
  public var url: URL? { source.item() }
}

/// The system's video player over the copy of a hand-off (`docs/protocols/attachments.md`, "On the
/// device"): the iOS counterpart of nyx-android's "Open with" of a video, which starts the device's
/// default player on the copy. The copy is in `ExportDirectory` like any other hand-off's, written
/// with `complete` protection into the dedicated `tmp/exports` and never named by the item.
///
/// - Only a video's "Open with" is played here: the copy of a document goes to the share sheet.
/// - The player reads the copy as a file and nothing else: no network, no picture in picture that
///   would outlive the sheet, no external playback, and no now-playing information.
/// - The hand-off ends the moment the player is gone, on every path (`ShareSheetExport`'s rule), so
///   the plaintext copy goes with it; the app lock closes the player (`closeForLock()`) and sweeps
///   what is left, and the next launch sweeps the rest.
/// - The app's own players are paused while it is up, so one player is audible at a time.
enum ExportVideoPlayer {
  /// Whether `ticket` is a video's "Open with", which the system player takes.
  static func plays(_ ticket: ExportHandoff) -> Bool {
    ticket.action == .openWith && ticket.mediaType.hasPrefix("video/")
  }

  /// The player of `ticket`, whose copy `directory` serves.
  ///
  /// - Throws: `NotAHandOffError` for anything but an "Open with"; `DocumentUnavailableError` for
  ///   a hand-off whose URL is not one.
  @MainActor
  static func request(for ticket: ExportHandoff, directory: ExportDirectory) throws
    -> VideoPlayerRequest
  {
    guard ticket.action == .openWith else { throw NotAHandOffError() }
    guard let url = URL(string: ticket.contentUri) else { throw DocumentUnavailableError() }
    return VideoPlayerRequest(
      source: ExportItemSource(url: url, claimedType: ticket.mediaType, directory: directory))
  }
}

/// Shows the system player: `SystemVideoPlayerPresenter` outside tests.
@MainActor
public protocol VideoPlayerPresenting: AnyObject {
  /// Shows the player of `request` and returns once it is gone, whatever the user did there; at
  /// once, with nothing shown, when it cannot be shown or the copy is no longer served.
  func present(_ request: VideoPlayerRequest) async

  /// The app lock's part: takes the player down at once, without animation, if one is up; its
  /// `present(_:)` returns then.
  func closeForLock()
}

/// A video's "Open with" (`docs/protocols/attachments.md`, "On the device"): its copy played by the
/// system player, and the hand-off reported finished once the player is gone, so the copy goes at
/// once.
@MainActor
public final class VideoPlayerExport {
  private let exports: any AttachmentExportRepository
  private let directory: ExportDirectory
  private let presenter: any VideoPlayerPresenting

  public init(
    exports: any AttachmentExportRepository, directory: ExportDirectory,
    presenter: any VideoPlayerPresenting
  ) {
    self.exports = exports
    self.directory = directory
    self.presenter = presenter
  }

  /// Whether `ticket` is a video's "Open with", which `present(_:)` plays.
  public static func plays(_ ticket: ExportHandoff) -> Bool {
    ExportVideoPlayer.plays(ticket)
  }

  /// Plays `ticket`'s copy, and ends the hand-off once the player is gone.
  ///
  /// - Throws: `NotAHandOffError` for anything but an "Open with", before anything shows; what
  ///   ending the hand-off throws.
  public func present(_ ticket: ExportHandoff) async throws {
    let request = try ExportVideoPlayer.request(for: ticket, directory: directory)
    await presenter.present(request)
    try await exports.finished(ticket: ticket)
  }

  /// The app lock's part: takes the player down if one is up, ending its hand-off.
  public func closeForLock() {
    presenter.closeForLock()
  }
}

/// The player view controller of one copy, which reports once it is gone and lets go of the file.
final class ExportPlayerController: AVPlayerViewController {
  private var onGone: (@MainActor () -> Void)?

  init(url: URL, onGone: @escaping @MainActor () -> Void) {
    self.onGone = onGone
    super.init(nibName: nil, bundle: nil)
    let player = AVPlayer(url: url)
    player.allowsExternalPlayback = false
    self.player = player
    allowsPictureInPicturePlayback = false
    updatesNowPlayingInfoCenter = false
    modalPresentationStyle = .fullScreen
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not available")
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if isBeingDismissed || presentingViewController == nil { finish() }
  }

  /// Stops the player, lets go of the file and reports once; a second call does nothing.
  func finish() {
    player?.pause()
    player?.replaceCurrentItem(with: nil)
    player = nil
    let gone = onGone
    onGone = nil
    gone?()
  }
}

/// The system player of UIKit, presented over the topmost view controller `host` gives. One shows
/// at a time: a request while one is up returns at once, as does one UIKit does not present. The
/// app's own `players` are paused before it shows, and the audio session is let go of afterwards
/// only when none of them is held, as `AttachmentPlayerFactory` lets it go.
@MainActor
public final class SystemVideoPlayerPresenter: VideoPlayerPresenting {
  private let host: () -> UIViewController?
  private let players: AttachmentPlayers
  private let audioSession: any VoiceAudioSession
  private let presentSheet: PresentSheet
  private var isPresenting = false
  private var shown: ExportPlayerController?

  public convenience init(host: @escaping () -> UIViewController?, players: AttachmentPlayers) {
    self.init(
      host: host, players: players, audioSession: AVAudioSession.sharedInstance(),
      presentSheet: SheetPresentation.present)
  }

  /// A presenter that shows its players through `presentSheet`, over `audioSession`.
  init(
    host: @escaping () -> UIViewController?, players: AttachmentPlayers,
    audioSession: any VoiceAudioSession, presentSheet: @escaping PresentSheet
  ) {
    self.host = host
    self.players = players
    self.audioSession = audioSession
    self.presentSheet = presentSheet
  }

  public func present(_ request: VideoPlayerRequest) async {
    guard !isPresenting, let host = host(), let url = request.url else { return }
    isPresenting = true
    defer { isPresenting = false }
    let top = SheetPresentation.top(of: host)
    players.pauseAll()
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let dismissed = ResumeOnce(continuation)
      let controller = ExportPlayerController(url: url) { dismissed.resume(()) }
      shown = controller
      playsAudio()
      // Also gone when UIKit did not present it, and when it is released after a dismissal in code
      presentSheet(controller, top) { dismissed.resume(()) }
    }
    shown = nil
    if players.count == 0 { endsAudio() }
  }

  /// The app lock's part: the player stops, lets go of its file and is taken down without
  /// animation, so it never shows above the lock screen.
  public func closeForLock() {
    guard let controller = shown else { return }
    shown = nil
    controller.finish()
    // UIKit refuses a dismissal while the presentation is still under way: it follows that
    let dismiss: () -> Void = { controller.presentingViewController?.dismiss(animated: false) }
    guard let coordinator = controller.transitionCoordinator else {
      dismiss()
      return
    }
    // Not queued, as for a transition that is not animated: its completion may never come
    if !coordinator.animate(alongsideTransition: nil, completion: { _ in dismiss() }) { dismiss() }
  }

  /// A movie's audio: it plays with the ringer off, as the app's own player does.
  private func playsAudio() {
    try? audioSession.setCategory(.playback, mode: .moviePlayback, options: [])
  }

  /// Lets other apps' audio resume.
  private func endsAudio() {
    try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
  }
}
