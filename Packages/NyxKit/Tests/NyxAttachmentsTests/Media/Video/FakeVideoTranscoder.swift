import CoreGraphics
import Foundation
import NyxDomain
import NyxFixtures

@testable import NyxAttachments

/// The port of nyx-android's `FakeVideoTranscoder`: a `VideoTranscoder` that transcodes nothing.
/// `probeAnswer` is what every probe reads, and each transcode runs `onTranscode` with the output
/// file and the checkpoint, by default writing `output` there and reading back `transcoded`. Every
/// call is recorded, and so is a transcode that ended by an error, cancellation included.
///
/// `@unchecked Sendable`: every field is behind `lock`.
final class FakeVideoTranscoder: VideoTranscoder, @unchecked Sendable {
  typealias OnTranscode =
    @Sendable (URL, @escaping @Sendable () throws -> Void) async throws ->
    TranscodeOutcome

  private let lock = NSLock()
  private var probeValue: VideoProbeOutcome
  private var outputValue: [UInt8]
  private var transcodedValue: TranscodeOutcome
  private var frameValue: @Sendable () -> CGImage?
  private var onTranscodeValue: OnTranscode?
  private var probed: [String] = []
  private var transcoded: [(String, URL, VideoProbe)] = []
  private var transcodedAt: [MediaQuality] = []
  private var stopped: [any Error] = []
  private var framed: [URL] = []

  init(
    probeAnswer: VideoProbeOutcome = .refused(.failed),
    output: [UInt8] = TestMp4.streamableVideo(),
    transcoded: TranscodeOutcome = .transcoded(width: 1_280, height: 720, durationMs: 7_400),
    frame: @escaping @Sendable () -> CGImage? = { nil }
  ) {
    probeValue = probeAnswer
    outputValue = output
    transcodedValue = transcoded
    frameValue = frame
  }

  var probeAnswer: VideoProbeOutcome {
    get { lock.withLock { probeValue } }
    set { lock.withLock { probeValue = newValue } }
  }

  var output: [UInt8] {
    get { lock.withLock { outputValue } }
    set { lock.withLock { outputValue = newValue } }
  }

  /// What a transcode by default reads back.
  var transcodedAnswer: TranscodeOutcome {
    get { lock.withLock { transcodedValue } }
    set { lock.withLock { transcodedValue = newValue } }
  }

  /// What `firstFrame(_:)` returns.
  var frame: @Sendable () -> CGImage? {
    get { lock.withLock { frameValue } }
    set { lock.withLock { frameValue = newValue } }
  }

  /// What a transcode does in place of writing `output` and reading back `transcodedAnswer`.
  var onTranscode: OnTranscode? {
    get { lock.withLock { onTranscodeValue } }
    set { lock.withLock { onTranscodeValue = newValue } }
  }

  var probes: [String] { lock.withLock { probed } }

  /// Each transcode: the source, the output file and the probe it was given.
  var transcodes: [(String, URL, VideoProbe)] { lock.withLock { transcoded } }

  /// The quality each transcode was asked for.
  var qualities: [MediaQuality] { lock.withLock { transcodedAt } }

  /// What each transcode that threw ended with.
  var stoppedBy: [any Error] { lock.withLock { stopped } }

  var frames: [URL] { lock.withLock { framed } }

  func probe(_ source: String) async -> VideoProbeOutcome {
    lock.withLock {
      probed.append(source)
      return probeValue
    }
  }

  func transcode(
    _ source: String, into output: URL, video: VideoProbe, quality: MediaQuality,
    checkpoint: @escaping @Sendable () throws -> Void
  ) async throws -> TranscodeOutcome {
    let (onTranscode, bytes, answer) = lock.withLock {
      transcoded.append((source, output, video))
      transcodedAt.append(quality)
      return (onTranscodeValue, outputValue, transcodedValue)
    }
    do {
      if let onTranscode { return try await onTranscode(output, checkpoint) }
      try Data(bytes).write(to: output)
      return answer
    } catch {
      lock.withLock { stopped.append(error) }
      // As the real one does: the output goes, and the error goes on
      try? FileManager.default.removeItem(at: output)
      throw error
    }
  }

  func firstFrame(_ video: URL) async -> CGImage? {
    let frame = lock.withLock {
      framed.append(video)
      return frameValue
    }
    return frame()
  }
}
