import NyxDesignSystem
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing

/// The control behind the voice bubble and the video viewer (`docs/protocols/attachments.md`, "On
/// the device"): one player at a time, opened and prepared on the first tap, paused and resumed on
/// the next, its position published while it plays, closed when the screen leaves. The app lock
/// releases the player under it and tells no listener, so the control reads the player as it ticks
/// and reflects a player gone idle as gone; the speed it plays at, from the chip on the bubble, and
/// the seek of the bubble's track and of the composer's pending note. nyx-android's
/// `AttachmentPlaybackControllerTest`, case for case.
///
/// Android's `TestScope` is a `BaseViewModel` whose jobs run the progress loop, on a `TestClock`;
/// its mocked `Player` is a `FakeAttachmentMediaPlayer`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
final class AttachmentPlaybackControllerTests {
  private static let item = "item-1"
  private static let otherItem = "item-2"

  private var published: [PlaybackUi?] = []
  private var failures = 0
  private var ended: [String] = []
  private var closed: [ObjectIdentifier] = []
  private let scope = BaseViewModel(logCategory: .attachments)
  private let clock = TestClock()

  @Test("should open, prepare and play on the first tap")
  func opensPreparesPlays() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }

    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    #expect(player.events == [.addListener, .setSpeed(1), .prepare, .play])
    #expect(controller.player === player)
    #expect(
      published.last
        == PlaybackUi(attachmentId: Self.item, isPlaying: false, positionMs: 0, durationMs: 7_400))
  }

  @Test("should pause the item that is playing on the next tap")
  func pausesOnNextTap() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)
    player.playbackState = .ready
    player.isPlaying = true

    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    #expect(player.count(.pause) == 1)
    #expect(closed.isEmpty)
    // The player stays open
    #expect(controller.player === player)
  }

  @Test("should resume a paused item on the next tap and restart one that ended")
  func resumesAndRestarts() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)
    player.playbackState = .ready
    player.isPlaying = false

    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)
    #expect(player.count(.seek(toMs: 0)) == 0)

    player.playbackState = .ended
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    #expect(player.count(.seek(toMs: 0)) == 1)
    #expect(player.count(.play) == 3)
  }

  @Test("should close the playing item when another one is tapped")
  func closesOnAnotherItem() {
    let first = FakeAttachmentMediaPlayer()
    let second = FakeAttachmentMediaPlayer()
    var players = [first, second]
    let controller = controller { _ in players.removeFirst() }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    controller.toggle(attachmentId: Self.otherItem, kind: .voice, durationMs: 3_000)

    #expect(closed == [ObjectIdentifier(first)])
    #expect(first.count(.removeListener) == 1)
    #expect(controller.player === second)
    #expect(published.last??.attachmentId == Self.otherItem)
  }

  @Test("should publish the position while the player plays and once more when it stops")
  func publishesWhilePlaying() async {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller(interval: .milliseconds(100)) { _ in player }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)
    let listener = player.listener
    player.playbackState = .ready
    player.isPlaying = true
    player.currentPositionMs = 1_000

    listener?.onIsPlayingChanged(true)
    #expect(await runCurrent(scope, clock: clock))
    #expect(
      published.last
        == PlaybackUi(
          attachmentId: Self.item, isPlaying: true, positionMs: 1_000, durationMs: 7_400))

    player.currentPositionMs = 1_100
    clock.advance(by: .milliseconds(100))
    #expect(await runCurrent(scope, clock: clock))
    #expect(published.last??.positionMs == 1_100)

    // The player stops on its own (the end, or a pause from outside): one last publish, then quiet
    player.isPlaying = false
    clock.advance(by: .milliseconds(100))
    #expect(await runCurrent(scope, clock: clock))
    #expect(published.last??.isPlaying == false)
    let count = published.count
    clock.advance(by: .milliseconds(500))
    #expect(await runCurrent(scope, clock: clock))
    // The loop ended
    #expect(published.count == count)
    #expect(scope.runningJobCount == 0)
  }

  @Test("should treat a player the lock released as gone and open a fresh one on the next tap")
  func lockReleasedPlayerIsGone() async {
    let first = FakeAttachmentMediaPlayer()
    let second = FakeAttachmentMediaPlayer()
    var players = [first, second]
    let controller = controller(interval: .milliseconds(100)) { _ in players.removeFirst() }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)
    let listener = first.listener
    first.playbackState = .ready
    first.isPlaying = true
    listener?.onIsPlayingChanged(true)
    #expect(await runCurrent(scope, clock: clock))

    // The lock releases it: the state is idle again, and nothing was told
    first.playbackState = .idle
    first.isPlaying = false
    clock.advance(by: .milliseconds(100))
    #expect(await runCurrent(scope, clock: clock))

    // The control shows nothing playing
    #expect(published.last == .some(nil))
    #expect(controller.player == nil)
    // Closing it again is left to the registry, which knows it is gone
    #expect(closed == [ObjectIdentifier(first)])

    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    #expect(controller.player === second)
    #expect(second.count(.prepare) == 1)
  }

  @Test("should take the player's own duration once it is ready")
  func takesOwnDuration() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)
    player.durationMs = 7_912

    player.listener?.onPlaybackStateChanged(.ready)

    #expect(published.last??.durationMs == 7_912)
  }

  @Test("should pause at the start when the player ends")
  func pausesAtStartOnEnd() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    player.listener?.onPlaybackStateChanged(.ended)

    #expect(player.count(.pause) == 1)
    #expect(player.count(.seek(toMs: 0)) == 1)
  }

  @Test("should report the item once it ends, after it is back at the start")
  func reportsTheEnd() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    player.listener?.onPlaybackStateChanged(.ready)
    #expect(ended.isEmpty)
    player.listener?.onPlaybackStateChanged(.ended)

    #expect(ended == [Self.item])
    #expect(player.count(.seek(toMs: 0)) == 1)
  }

  @Test("should close the player and say so once when it fails")
  func closesOnFailure() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    player.listener?.onPlayerError("AVError(-11829)")

    #expect(closed == [ObjectIdentifier(player)])
    #expect(failures == 1)
    #expect(published.last == .some(nil))
  }

  @Test("should say so once and hold nothing when the player cannot be opened")
  func unopenable() {
    let controller = controller { _ in throw TestFailure("no row") }

    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    #expect(failures == 1)
    #expect(controller.player == nil)
    #expect(published.isEmpty)
  }

  @Test("should close the open player when the screen leaves")
  func closesOnLeave() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    controller.stop()

    #expect(closed == [ObjectIdentifier(player)])
    #expect(controller.player == nil)
    #expect(published.last == .some(nil))
  }

  // MARK: Speed

  @Test("should cycle the speed 1, 1_5, 2 and back, on the open player each time")
  func cyclesSpeed() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)
    #expect(published.last??.speed == 1)

    let seen = (0..<3).map { _ -> Float in
      controller.cycleSpeed()
      return published.last??.speed ?? 0
    }

    #expect(seen == [1.5, 2, 1])
    #expect(player.events.compactMap(\.speed) == [1, 1.5, 2, 1])
  }

  @Test("should open the next note at the speed the last one was left at")
  func nextNoteKeepsSpeed() {
    let first = FakeAttachmentMediaPlayer()
    let second = FakeAttachmentMediaPlayer()
    var players = [first, second]
    let controller = controller { _ in players.removeFirst() }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)
    controller.cycleSpeed()
    controller.cycleSpeed()

    controller.toggle(attachmentId: Self.otherItem, kind: .voice, durationMs: 3_000)

    #expect(second.count(.setSpeed(2)) == 1)
    #expect(published.last??.speed == 2)
  }

  @Test("should apply the speed before preparing")
  func speedBeforePrepare() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }

    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    let speedAt = player.events.firstIndex(of: .setSpeed(1))
    let prepareAt = player.events.firstIndex(of: .prepare)
    #expect(speedAt != nil && prepareAt != nil && speedAt! < prepareAt!)
  }

  @Test("should start the first note at the speed stored from an earlier session")
  func storedSpeed() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller(storedSpeed: 2) { _ in player }

    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    #expect(player.count(.setSpeed(2)) == 1)
    #expect(published.last??.speed == 2)
  }

  @Test("should fall back to 1x for a stored speed it has no step for")
  func unknownStoredSpeed() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller(storedSpeed: 0) { _ in player }

    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    #expect(player.count(.setSpeed(1)) == 1)
  }

  @Test("should report each chosen speed to be stored")
  func reportsChosenSpeed() {
    var chosen: [Float] = []
    let controller = controller(
      onSpeedChosen: { chosen.append($0) }, open: { _ in FakeAttachmentMediaPlayer() })

    controller.cycleSpeed()
    controller.cycleSpeed()
    controller.cycleSpeed()

    #expect(chosen == [1.5, 2, 1])
  }

  // MARK: Seek

  @Test("should move the open note by the player's length and leave it paused or playing as it was")
  func seeksByPlayerLength() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)
    player.playbackState = .ready
    player.isPlaying = false
    // The sender claimed 7.4 s; the file is shorter
    player.durationMs = 5_000

    controller.seekTo(attachmentId: Self.item, kind: .voice, durationMs: 7_400, fraction: 0.5)

    #expect(player.count(.seek(toMs: 2_500)) == 1)
    #expect(player.count(.play) == 1)
    player.currentPositionMs = 2_500
    controller.seekTo(attachmentId: Self.item, kind: .voice, durationMs: 7_400, fraction: 0.5)
    #expect(published.last??.positionMs == 2_500)
    #expect(published.last??.isPlaying == false)
  }

  @Test("should hold a seek on a player that is not ready and apply it on the first ready")
  func holdsSeekUntilReady() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    controller.seekTo(attachmentId: Self.item, kind: .voice, durationMs: 7_400, fraction: 0.5)
    #expect(player.events.allSatisfy { $0.seekPosition == nil })

    player.durationMs = 5_000
    player.listener?.onPlaybackStateChanged(.ready)

    #expect(player.count(.seek(toMs: 2_500)) == 1)
  }

  @Test("should land a held seek when sound starts, if the player never told ready")
  func landsHeldSeekWhenPlayingStarts() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)
    controller.seekTo(attachmentId: Self.item, kind: .voice, durationMs: 7_400, fraction: 0.5)

    // Playing, but the player does not know its length yet: the seek waits
    player.isPlaying = true
    player.listener?.onIsPlayingChanged(true)
    #expect(player.events.allSatisfy { $0.seekPosition == nil })

    player.durationMs = 5_000
    player.listener?.onIsPlayingChanged(true)
    #expect(player.count(.seek(toMs: 2_500)) == 1)

    // Once landed it is not applied again, by ready or by another start
    player.listener?.onPlaybackStateChanged(.ready)
    player.listener?.onIsPlayingChanged(true)
    #expect(player.count(.seek(toMs: 2_500)) == 1)
  }

  @Test("should do nothing to an open note whose length nobody knows")
  func unknownLengthSeeksNothing() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 0)
    player.playbackState = .ready

    controller.seekTo(attachmentId: Self.item, kind: .voice, durationMs: 0, fraction: 0.5)

    #expect(player.events.allSatisfy { $0.seekPosition == nil })
  }

  @Test(
    "should open a note that is not the current one and play it from the fraction once ready")
  func opensOtherNoteFromFraction() {
    let first = FakeAttachmentMediaPlayer()
    let second = FakeAttachmentMediaPlayer()
    var players = [first, second]
    let controller = controller { _ in players.removeFirst() }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    controller.seekTo(attachmentId: Self.otherItem, kind: .voice, durationMs: 3_000, fraction: 0.5)

    #expect(closed == [ObjectIdentifier(first)])
    #expect(second.events == [.addListener, .setSpeed(1), .prepare, .play])
    second.durationMs = 3_000
    second.listener?.onPlaybackStateChanged(.ready)
    #expect(second.count(.seek(toMs: 1_500)) == 1)
    #expect(published.last??.attachmentId == Self.otherItem)
  }

  @Test("should open a note whose length is unknown and still reach the fraction")
  func opensUnknownLengthNote() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }

    controller.seekTo(attachmentId: Self.item, kind: .voice, durationMs: nil, fraction: 0.5)

    player.durationMs = 4_000
    player.listener?.onPlaybackStateChanged(.ready)
    #expect(player.count(.seek(toMs: 2_000)) == 1)
  }

  @Test("should reopen a note whose player was released and go to the fraction")
  func reopensReleasedNote() {
    let first = FakeAttachmentMediaPlayer()
    let second = FakeAttachmentMediaPlayer()
    var players = [first, second]
    let controller = controller { _ in players.removeFirst() }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)
    first.playbackState = .idle

    controller.seekTo(attachmentId: Self.item, kind: .voice, durationMs: 7_400, fraction: 0.5)

    #expect(controller.player === second)
    second.durationMs = 7_400
    second.listener?.onPlaybackStateChanged(.ready)
    #expect(second.count(.seek(toMs: 3_700)) == 1)
  }

  @Test("should clamp a seek to the ends of the note, short of the very end")
  func clampsSeek() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)
    player.playbackState = .ready
    player.durationMs = 7_400

    controller.seekTo(attachmentId: Self.item, kind: .voice, durationMs: 7_400, fraction: 1.7)
    controller.seekTo(attachmentId: Self.item, kind: .voice, durationMs: 7_400, fraction: -0.3)

    #expect(player.count(.seek(toMs: 7_399)) == 1)
    #expect(player.count(.seek(toMs: 0)) == 1)
  }

  @Test("should close only the item it is asked about")
  func stopsOnlyTheNamedItem() {
    let player = FakeAttachmentMediaPlayer()
    let controller = controller { _ in player }
    controller.toggle(attachmentId: Self.item, kind: .voice, durationMs: 7_400)

    controller.stopIfOpen("another-item")
    #expect(closed.isEmpty)

    controller.stopIfOpen(Self.item)
    #expect(closed == [ObjectIdentifier(player)])
    #expect(published.last == .some(nil))
  }

  // MARK: Fixtures

  private func controller(
    interval: Duration = .milliseconds(250),
    storedSpeed: Float? = nil,
    onSpeedChosen: @escaping @MainActor (Float) -> Void = { _ in },
    open: @escaping @MainActor (String) throws -> FakeAttachmentMediaPlayer
  ) -> AttachmentPlaybackController {
    AttachmentPlaybackController(
      scope: scope,
      openPlayer: { id, _ in try open(id) },
      closePlayer: { [unowned self] in closed.append(ObjectIdentifier($0)) },
      onPlayback: { [unowned self] in published.append($0) },
      onFailure: { [unowned self] in failures += 1 },
      clock: clock,
      progressInterval: interval,
      storedSpeed: storedSpeed,
      onSpeedChosen: onSpeedChosen,
      onEnded: { [unowned self] in ended.append($0) })
  }
}
