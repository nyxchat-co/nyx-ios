import AVFoundation
import Foundation
import NyxDesignSystem
import NyxTestSupport
import Testing

/// `AVAttachmentMediaPlayer`, the one adapter of a real `AVPlayer` to the control's player
/// (iOS-only: nyx-android's control drives Media3's `Player` itself, and every control and view
/// model case drives a `FakeAttachmentMediaPlayer`). A player without an item is idle, as the app
/// lock leaves one it released, so the control opens a fresh one rather than playing it; the end
/// is the current item's alone, and a seek leaves it; a failure is told by its code alone; and the
/// player follows its item only while a listener is there.
///
/// The items are a tenth of a second of silence written for the test as a WAV file, or a file that
/// is not there; the cases that play one use three seconds. An end is posted as the player's item
/// would post it, and a case waits for the main queue the player hears it on, or for what the
/// player tells.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AVAttachmentMediaPlayerTests {
  @Test("a player with no item is idle, not playing, with no length")
  func noItemIsIdle() {
    let player = AVAttachmentMediaPlayer(player: AVPlayer())

    #expect(player.playbackState == .idle)
    #expect(!player.isPlaying)
    #expect(player.durationMs == nil)
    #expect(player.currentPositionMs == 0)
  }

  @Test("a player whose item the app lock released is idle again")
  func releasedIsIdle() throws {
    let file = try Self.silence()
    defer { try? FileManager.default.removeItem(at: file) }
    let avPlayer = AVPlayer(playerItem: AVPlayerItem(url: file))
    let player = AVAttachmentMediaPlayer(player: avPlayer)
    #expect(player.playbackState != .idle)

    avPlayer.replaceCurrentItem(with: nil)

    #expect(player.playbackState == .idle)
    #expect(player.durationMs == nil)
  }

  @Test("the end of the current item is told and kept, and the end of another is not")
  func endOfCurrentItemOnly() async throws {
    let file = try Self.silence()
    defer { try? FileManager.default.removeItem(at: file) }
    let item = AVPlayerItem(url: file)
    let player = AVAttachmentMediaPlayer(player: AVPlayer(playerItem: item))
    let listener = RecordingListener()
    player.addListener(listener)
    defer { player.removeListener(listener) }

    // When another item ends
    Self.postEnd(of: AVPlayerItem(url: file))
    await Self.mainQueueDrained()

    // Then nothing is told
    #expect(!listener.states.contains(.ended))
    #expect(player.playbackState != .ended)

    // When the current one ends
    Self.postEnd(of: item)
    await Self.mainQueueDrained()

    // Then its end is told once, and kept
    #expect(listener.states.filter { $0 == .ended }.count == 1)
    #expect(player.playbackState == .ended)
  }

  @Test("a seek after the end leaves the ended state")
  func seekLeavesEnd() async throws {
    let file = try Self.silence()
    defer { try? FileManager.default.removeItem(at: file) }
    let item = AVPlayerItem(url: file)
    let player = AVAttachmentMediaPlayer(player: AVPlayer(playerItem: item))
    let listener = RecordingListener()
    player.addListener(listener)
    defer { player.removeListener(listener) }
    Self.postEnd(of: item)
    await Self.mainQueueDrained()
    #expect(player.playbackState == .ended)

    player.seek(toMs: 0)

    #expect(player.playbackState != .ended)
    #expect(player.playbackState != .idle)
  }

  @Test("the player follows its item while a listener is there, and no more once the last goes")
  func followsWhileListened() async throws {
    let file = try Self.silence()
    defer { try? FileManager.default.removeItem(at: file) }
    let item = AVPlayerItem(url: file)
    let player = AVAttachmentMediaPlayer(player: AVPlayer(playerItem: item))
    let first = RecordingListener()
    let second = RecordingListener()
    player.addListener(first)
    player.addListener(second)

    // When one of the two goes, then the item ends
    player.removeListener(first)
    Self.postEnd(of: item)
    await Self.mainQueueDrained()

    // Then the one left is told
    #expect(second.states.filter { $0 == .ended }.count == 1)
    #expect(!first.states.contains(.ended))

    // When the last goes too, then the item ends again after a seek
    player.seek(toMs: 0)
    player.removeListener(second)
    Self.postEnd(of: item)
    await Self.mainQueueDrained()

    // Then the end is not followed any more
    #expect(player.playbackState != .ended)
    #expect(second.states.filter { $0 == .ended }.count == 1)
  }

  @Test("a player told to play before its item is loaded tells ready once it can play")
  func tellsReadyAfterPlayOnLoadingItem() async throws {
    let file = try Self.silence(seconds: 3)
    defer { try? FileManager.default.removeItem(at: file) }
    let avPlayer = AVPlayer(playerItem: AVPlayerItem(url: file))
    let player = AVAttachmentMediaPlayer(player: avPlayer)
    let listener = RecordingListener()
    player.addListener(listener)

    // The control opens the item and plays at once, before the player says it is ready
    player.play()

    #expect(await waitUntil { listener.states.contains(.ready) })
    #expect(listener.states.filter { $0 == .ready }.count == 1)
    player.pause()
    player.removeListener(listener)
  }

  @Test("a state is told once, however many observations of the player agree on it")
  func statesAreToldOnChange() async throws {
    let file = try Self.silence(seconds: 3)
    defer { try? FileManager.default.removeItem(at: file) }
    let player = AVAttachmentMediaPlayer(player: AVPlayer(playerItem: AVPlayerItem(url: file)))
    let listener = RecordingListener()
    player.addListener(listener)
    player.play()
    #expect(await waitUntil { listener.states.contains(.ready) })

    player.pause()
    player.play()
    await Self.mainQueueDrained()
    await Self.mainQueueDrained()

    #expect(zip(listener.states, listener.states.dropFirst()).allSatisfy { $0 != $1 })
    player.pause()
    player.removeListener(listener)
  }

  @Test("a speed chosen while paused is kept for the next play and does not start the player")
  func speedWhilePausedWaitsForPlay() throws {
    let file = try Self.silence()
    defer { try? FileManager.default.removeItem(at: file) }
    let avPlayer = AVPlayer(playerItem: AVPlayerItem(url: file))
    let player = AVAttachmentMediaPlayer(player: avPlayer)

    player.setPlaybackSpeed(1.5)

    #expect(avPlayer.defaultRate == 1.5)
    #expect(avPlayer.rate == 0)

    player.play()

    #expect(avPlayer.rate == 1.5)
    player.pause()
  }

  @Test("a speed chosen while playing takes effect at once")
  func speedWhilePlayingChangesRate() throws {
    let file = try Self.silence()
    defer { try? FileManager.default.removeItem(at: file) }
    let avPlayer = AVPlayer(playerItem: AVPlayerItem(url: file))
    let player = AVAttachmentMediaPlayer(player: avPlayer)
    player.play()
    #expect(avPlayer.rate == 1)

    player.setPlaybackSpeed(2)

    #expect(avPlayer.rate == 2)
    #expect(avPlayer.defaultRate == 2)
    player.pause()
  }

  @Test("a failure is told by its code alone, and a failed player is idle")
  func failureByCodeAlone() async throws {
    let missing = FileManager.default.temporaryDirectory.appendingPathComponent(
      "nyx-secret-name-\(UUID().uuidString).m4a")
    let avPlayer = AVPlayer()
    let player = AVAttachmentMediaPlayer(player: avPlayer)
    let listener = RecordingListener()
    player.addListener(listener)
    defer { player.removeListener(listener) }

    let item = AVPlayerItem(url: missing)
    avPlayer.replaceCurrentItem(with: item)

    #expect(await waitUntil { !listener.errors.isEmpty })
    let code = try #require((item.error as NSError?)?.code)
    #expect(listener.errors == ["AVError(\(code))"])
    #expect(!listener.errors.contains { $0.contains("nyx-secret-name") })
    #expect(player.playbackState == .idle)
  }

  // MARK: Fixtures

  /// Posts the end of `item` as the item does once it played to its end.
  private static func postEnd(of item: AVPlayerItem) {
    NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)
  }

  /// Returns once the main queue has run what was queued on it before, where the player hears an
  /// item's end.
  private static func mainQueueDrained() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      OperationQueue.main.addOperation { continuation.resume() }
    }
  }

  /// `seconds` of silence (a tenth of a second by default), 8 kHz mono 16-bit PCM, as a WAV file
  /// of its own in the temporary directory.
  private static func silence(seconds: Double = 0.1) throws -> URL {
    let sampleRate: UInt32 = 8_000
    let samples = Data(count: Int(Double(sampleRate) * seconds) * 2)
    var wav = Data()
    func append<Value: FixedWidthInteger>(_ value: Value) {
      withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
    }
    wav.append(contentsOf: Array("RIFF".utf8))
    append(UInt32(36 + samples.count))
    wav.append(contentsOf: Array("WAVEfmt ".utf8))
    append(UInt32(16))
    append(UInt16(1))
    append(UInt16(1))
    append(sampleRate)
    append(sampleRate * 2)
    append(UInt16(2))
    append(UInt16(16))
    wav.append(contentsOf: Array("data".utf8))
    append(UInt32(samples.count))
    wav.append(samples)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(
      "AVAttachmentMediaPlayerTests-\(UUID().uuidString).wav")
    try wav.write(to: file)
    return file
  }
}

/// What a player told its listener, in order.
@MainActor
private final class RecordingListener: AttachmentMediaPlayerListener {
  private(set) var playing: [Bool] = []
  private(set) var states: [AttachmentPlayerState] = []
  private(set) var errors: [String] = []

  func onIsPlayingChanged(_ isPlaying: Bool) { playing.append(isPlaying) }

  func onPlaybackStateChanged(_ state: AttachmentPlayerState) { states.append(state) }

  func onPlayerError(_ codeName: String) { errors.append(codeName) }
}
