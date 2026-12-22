import AVFoundation
import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFixtures
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// The port of nyx-android's `TransformerVideoTranscoderTest` against
/// `AVFoundationVideoTranscoder` (`docs/protocols/attachments.md`, "On the device", the video row):
/// the bitrate that fits a length into 95 MiB, the output size with the rotation applied, the probe
/// that refuses more than 15 minutes before anything is transcoded, and the container every
/// transcode writes.
///
/// Android cannot encode a frame on the JVM, so it drives Media3's muxer by hand and stops a
/// Transformer that waits for a codec; the simulator has AVFoundation's encoders, so here every
/// case runs a real transcode of a video `TestMedia` writes, with what a camera's recording
/// carries. The checks on Media3's metadata provider are Android's only (see Platform differences
/// in `docs/parity.md`); their iOS counterpart is the container of a real transcode.
@Suite(.timeLimit(.minutes(3)))
struct AVFoundationVideoTranscoderTests {
  private static let minuteMs: Int64 = 60_000

  private let folder = TemporaryFolder("NyxVideoTranscoderTests")

  private func transcoder() -> AVFoundationVideoTranscoder {
    AVFoundationVideoTranscoder(pollInterval: .milliseconds(1))
  }

  private func file(_ name: String) throws -> URL {
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    return folder.url.appending(path: name)
  }

  private func uri(_ url: URL) -> String { "file://" + url.path(percentEncoded: false) }

  private static func bytes(_ url: URL) throws -> [UInt8] { [UInt8](try Data(contentsOf: url)) }

  private static func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
  }

  private func check(_ bytes: [UInt8]) throws -> GuardResult {
    let url = try file("\(UUID().uuidString).mp4")
    try Data(bytes).write(to: url)
    return ContainerMetadataGuard.checkMp4(fileAt: url)
  }

  /// A quarter turn clockwise, as a phone held upright records 1920 x 1080 turned.
  private static func quarterTurn(height: Int) -> CGAffineTransform {
    CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0)
  }

  // MARK: - The bitrate

  @Test(
    "should keep a short video at the ceiling and bring a long one down so that it fits 95 MiB")
  func bitRateFitsTheBudget() throws {
    let minutes: [Int64] = [1, 3, 4, 5, 10, 15]
    let rates = try minutes.map {
      try AVFoundationVideoTranscoder.videoBitRate($0 * Self.minuteMs, .standard)
    }

    // A clip of a few minutes gets the ceiling, and from there on the rate only falls
    #expect(rates[0] == AVFoundationVideoTranscoder.maxVideoBitRate)
    #expect(rates[1] == AVFoundationVideoTranscoder.maxVideoBitRate)
    #expect(zip(rates, rates.dropFirst()).allSatisfy { $1 <= $0 }, "\(rates)")
    #expect(rates[2] < AVFoundationVideoTranscoder.maxVideoBitRate, "\(rates)")

    // ...and video plus audio at their nominal rates, with the container's reserve, stay within
    // 95 MiB with room for an encoder that overshoots by 8 %
    for (index, length) in minutes.enumerated() {
      let seconds = length * 60
      let bytes =
        (Int64(rates[index]) + Int64(AVFoundationVideoTranscoder.audioBitRate)) * seconds / 8
        + AVFoundationVideoTranscoder.containerReserveBytes
      #expect(
        bytes * 108 / 100 <= AVFoundationVideoTranscoder.budgetBytes,
        "\(length) min: \(bytes) bytes")
    }
  }

  @Test("should give a 10-minute and a 15-minute video the rates that fill most of the budget")
  func bitRateFillsTheBudget() throws {
    let tenMinutes = try AVFoundationVideoTranscoder.videoBitRate(10 * Self.minuteMs, .standard)
    let fifteenMinutes = try AVFoundationVideoTranscoder.videoBitRate(15 * Self.minuteMs, .standard)

    // Not starved either: at least 85 % of what the budget allows the video
    for (rate, seconds) in [(tenMinutes, Int64(600)), (fifteenMinutes, Int64(900))] {
      let allowed =
        (AVFoundationVideoTranscoder.budgetBytes
          - AVFoundationVideoTranscoder.containerReserveBytes) * 8 / seconds
        - Int64(AVFoundationVideoTranscoder.audioBitRate)
      #expect(Int64(rate) >= allowed * 85 / 100, "\(rate) of \(allowed)")
    }
    #expect(tenMinutes == 1_055_010)
    #expect(fifteenMinutes == 664_939)
  }

  @Test("should refuse a length the transcoder does not take")
  func bitRateRefusesALength() {
    for length: Int64 in [0, -1, 900_001] {
      #expect(throws: VideoBitRateError()) {
        try AVFoundationVideoTranscoder.videoBitRate(length, .standard)
      }
    }
  }

  // MARK: - The media quality

  @Test(
    "should give an HD video a higher ceiling, and the same rate as standard once the budget decides"
  )
  func hdBitRateCeiling() throws {
    let short: Int64 = 30_000
    #expect(
      try AVFoundationVideoTranscoder.videoBitRate(short, .standard)
        == AVFoundationVideoTranscoder.maxVideoBitRate)
    #expect(try AVFoundationVideoTranscoder.videoBitRate(short, .hd) == 6_000_000)
    // 15 minutes: 95 MiB leaves less than the standard ceiling, so the two levels meet
    #expect(
      try AVFoundationVideoTranscoder.videoBitRate(15 * Self.minuteMs, .standard)
        == AVFoundationVideoTranscoder.videoBitRate(15 * Self.minuteMs, .hd))
  }

  @Test(
    "should keep an HD video of any length within 95 MiB, with room for an encoder that overshoots")
  func hdBitRateFitsTheBudget() throws {
    for seconds: Int64 in [1, 10, 60, 120, 180, 240, 300, 600, 900] {
      let rate = try AVFoundationVideoTranscoder.videoBitRate(seconds * 1_000, .hd)
      let bytes =
        (Int64(rate) + Int64(AVFoundationVideoTranscoder.audioBitRate)) * seconds / 8
        + AVFoundationVideoTranscoder.containerReserveBytes
      #expect(
        bytes * 108 / 100 <= AVFoundationVideoTranscoder.budgetBytes, "\(seconds) s: \(bytes) bytes"
      )
      #expect(rate <= MediaEncodings.video(.hd).maxBitRate, "\(seconds) s: \(rate)")
    }
  }

  @Test("should bring an HD video's long edge to 1 920 px, never up")
  func hdOutputSize() {
    let cases: [(VideoProbe, (Int, Int))] = [
      (
        VideoProbe(width: 3_840, height: 2_160, rotationDegrees: 0, durationMs: 1_000),
        (1_920, 1_080)
      ),
      (
        VideoProbe(width: 3_840, height: 2_160, rotationDegrees: 90, durationMs: 1_000),
        (1_080, 1_920)
      ),
      (
        VideoProbe(width: 1_920, height: 1_080, rotationDegrees: 0, durationMs: 1_000),
        (1_920, 1_080)
      ),
      (VideoProbe(width: 1_280, height: 720, rotationDegrees: 0, durationMs: 1_000), (1_280, 720)),
      (VideoProbe(width: 639, height: 359, rotationDegrees: 0, durationMs: 1_000), (638, 358)),
    ]
    for (probe, size) in cases {
      #expect(AVFoundationVideoTranscoder.outputSize(probe, .hd) == size, "\(probe)")
    }
    // The same probe at standard stays at 1 280
    #expect(
      AVFoundationVideoTranscoder.outputSize(
        VideoProbe(width: 3_840, height: 2_160, rotationDegrees: 0, durationMs: 1_000), .standard)
        == (1_280, 720))
  }

  // MARK: - The output size

  @Test("should bring the long edge as it is shown to 1 280 px, with the rotation applied")
  func outputSizeWithTheRotation() {
    let cases: [(VideoProbe, (Int, Int))] = [
      (
        VideoProbe(width: 1_920, height: 1_080, rotationDegrees: 0, durationMs: 1_000), (1_280, 720)
      ),
      // A phone held upright records 1920 x 1080 turned a quarter
      (
        VideoProbe(width: 1_920, height: 1_080, rotationDegrees: 90, durationMs: 1_000),
        (720, 1_280)
      ),
      (
        VideoProbe(width: 1_920, height: 1_080, rotationDegrees: 270, durationMs: 1_000),
        (720, 1_280)
      ),
      (
        VideoProbe(width: 1_920, height: 1_080, rotationDegrees: 180, durationMs: 1_000),
        (1_280, 720)
      ),
      (
        VideoProbe(width: 3_840, height: 2_160, rotationDegrees: 90, durationMs: 1_000),
        (720, 1_280)
      ),
      (
        VideoProbe(width: 1_080, height: 1_920, rotationDegrees: 0, durationMs: 1_000), (720, 1_280)
      ),
      (
        VideoProbe(width: 4_000, height: 3_000, rotationDegrees: 0, durationMs: 1_000), (1_280, 960)
      ),
    ]
    for (probe, size) in cases {
      #expect(AVFoundationVideoTranscoder.outputSize(probe, .standard) == size, "\(probe)")
    }
  }

  @Test("should never scale a video up, and keep both sides even for the encoder")
  func outputSizeNeverUp() {
    func size(_ width: Int, _ height: Int, _ rotation: Int = 0) -> (Int, Int) {
      AVFoundationVideoTranscoder.outputSize(
        VideoProbe(width: width, height: height, rotationDegrees: rotation, durationMs: 1_000),
        .standard)
    }
    #expect(size(640, 480) == (640, 480))
    #expect(size(640, 480, 90) == (480, 640))
    #expect(size(1_280, 720) == (1_280, 720))
    // Odd sides go down to even ones, and nothing comes to less than 2 px
    #expect(size(639, 359) == (638, 358))
    #expect(size(2_560, 1_069) == (1_280, 534))
    #expect(size(1, 1) == (2, 2))
  }

  // MARK: - The frame rate

  @Test("should render at least 1 and at most 60 fps, and 30 fps for a rate that is not above 0")
  func frameDurationOfARate() {
    let cases: [(Float, Int32)] = [
      (0.2, 1), (0.25, 1), (0.49, 1), (0.5, 1), (1, 1), (24, 24), (29.97, 30), (60, 60),
      (120, 60), (.infinity, 60), (0, 30), (-1, 30), (.nan, 30),
    ]
    for (rate, fps) in cases {
      let duration = AVFoundationVideoTranscoder.frameDuration(nominalFrameRate: rate)
      #expect(duration == CMTime(value: 1, timescale: fps), "\(rate) fps")
      #expect(duration.isValid && duration > .zero, "\(rate) fps")
    }
  }

  @Test("should transcode a video under half a frame a second, as a slideshow has, without raising")
  func transcodesASlideshow() async throws {
    // Given - two frames 4 s apart, over 5 s
    let input = try file("slideshow.mp4")
    try await TestMedia.write(input, frames: 2, fps: 1, durationMs: 5_000)
    let track = try #require(
      try await AVURLAsset(url: input).loadTracks(withMediaType: .video).first)
    let rate = try await track.load(.nominalFrameRate)
    #expect(rate > 0 && rate < 0.5, "\(rate) fps")
    let output = try file("out.mp4")
    let probe = VideoProbe(width: 320, height: 240, rotationDegrees: 0, durationMs: 5_000)

    // When
    let outcome = try await transcoder().transcode(
      uri(input), into: output, video: probe, quality: .standard
    ) {}

    // Then
    guard case .transcoded(let width, let height, let durationMs) = outcome else {
      Issue.record("\(outcome)")
      return
    }
    #expect((width, height) == (320, 240))
    #expect(durationMs >= 4_900, "\(durationMs) ms")
  }

  // MARK: - The container

  /// A camera's recording turned a quarter, with sound and everything a camera's input carries,
  /// transcoded; its output.
  private func transcodedCameraVideo() async throws -> (URL, TranscodeOutcome) {
    let input = try file("camera.mp4")
    try await TestMedia.write(
      input, width: 320, height: 240, frames: 30, transform: Self.quarterTurn(height: 240),
      audioSeconds: 1, metadata: TestMedia.cameraMetadata())
    let probe = VideoProbe(width: 320, height: 240, rotationDegrees: 90, durationMs: 1_000)
    let output = try file("out.mp4")
    let outcome = try await transcoder().transcode(
      uri(input), into: output, video: probe, quality: .standard
    ) {}
    return (output, outcome)
  }

  @Test(
    "should write every container time zero, no udta, meta or uuid, and the moov before the mdat")
  func containerOfATranscode() async throws {
    // Given / When - an H.264 and an AAC track, with everything a camera's input carries
    let (output, outcome) = try await transcodedCameraVideo()

    // Then - upright, its sides even, its length read back
    guard case .transcoded(let width, let height, let durationMs) = outcome else {
      Issue.record("\(outcome)")
      return
    }
    #expect((width, height) == (240, 320))
    #expect((900...1_100).contains(durationMs), "\(durationMs) ms")
    let bytes = try Self.bytes(output)
    // ...the times
    #expect(TestMp4.times(bytes, "mvhd") == [[0, 0]])
    #expect(TestMp4.times(bytes, "tkhd") == [[0, 0], [0, 0]])
    #expect(TestMp4.times(bytes, "mdhd") == [[0, 0], [0, 0]])
    // ...no metadata box anywhere
    let types = TestMp4.boxes(bytes).map(\.type)
    #expect(!types.contains { $0 == "udta" || $0 == "meta" || $0 == "uuid" }, "\(types)")
    #expect(types.contains("avc1") && types.contains("mp4a"), "\(types)")
    // ...the streamable layout: the moov first, then the samples
    #expect(TestMp4.topLevel(bytes) == ["ftyp", "moov", "mdat"])
    // ...frames turned upright, so the track carries no turn
    let track = try #require(
      try await AVURLAsset(url: output).loadTracks(withMediaType: .video).first)
    #expect(try await track.load(.preferredTransform) == .identity)
    // ...and the guard passes it
    #expect(ContainerMetadataGuard.checkMp4(fileAt: output) == .clean)
  }

  /// Android shows this with Transformer's default muxer; here it is `AVAssetWriter` left to its
  /// defaults, as the camera's recording above is written.
  @Test(
    "should keep the camera's creation time and location with Transformer's default muxer, which the guard refuses"
  )
  func defaultWriterKeepsTheMetadata() async throws {
    // Given / When - AVAssetWriter with the camera's metadata and no scrub
    let input = try file("camera.mp4")
    try await TestMedia.write(input, frames: 2, metadata: TestMedia.cameraMetadata())

    // Then - this is why the transcoder writes no metadata, scrubs and checks
    let bytes = try Self.bytes(input)
    #expect(TestMp4.times(bytes, "mvhd") != [[0, 0]])
    #expect(TestMp4.boxes(bytes).contains { $0.type == "udta" || $0.type == "meta" })
    #expect(ContainerMetadataGuard.checkMp4(fileAt: input) != .clean)
  }

  @Test("should refuse the muxer's own output once a time in it is patched")
  func refusesAPatchedTime() async throws {
    let (output, _) = try await transcodedCameraVideo()
    let bytes = try Self.bytes(output)

    let cases: [(String, [UInt8])] = [
      ("mvhd creation", TestMp4.withCreationTime(bytes, "mvhd", 3_900_000_000)),
      ("video tkhd modification", TestMp4.withModificationTime(bytes, "tkhd", 1, index: 0)),
      ("audio tkhd creation", TestMp4.withCreationTime(bytes, "tkhd", 1, index: 1)),
      ("video mdhd creation", TestMp4.withCreationTime(bytes, "mdhd", 7, index: 0)),
      ("audio mdhd modification", TestMp4.withModificationTime(bytes, "mdhd", 7, index: 1)),
    ]
    for (name, patched) in cases {
      let result = try check(patched)
      guard case .rejected(let found) = result else {
        Issue.record("\(name): \(result)")
        continue
      }
      #expect(found.hasSuffix(" time"), "\(name): \(found)")
    }
  }

  // MARK: - The probe

  @Test("should read the coded size, the rotation and the length of a picked video")
  func probeReads() async throws {
    // Given
    let input = try file("video.mp4")
    try await TestMedia.write(
      input, width: 1_920, height: 1_080, frames: 2, transform: Self.quarterTurn(height: 1_080),
      durationMs: 61_500)

    // When
    let probed = await transcoder().probe(uri(input))

    // Then
    #expect(
      probed
        == .probed(VideoProbe(width: 1_920, height: 1_080, rotationDegrees: 90, durationMs: 61_500))
    )
    guard case .probed(let video) = probed else { return }
    #expect((video.displayWidth, video.displayHeight) == (1_080, 1_920))
  }

  @Test("should refuse a video over 15 minutes, and take one of exactly 15")
  func probeRefusesOver15Minutes() async throws {
    let over = try file("over.mp4")
    try await TestMedia.write(over, frames: 2, durationMs: 900_001)
    let exactly = try file("exactly.mp4")
    try await TestMedia.write(exactly, frames: 2, durationMs: 900_000)

    #expect(await transcoder().probe(uri(over)) == .refused(.tooLong))
    guard case .probed(let video) = await transcoder().probe(uri(exactly)) else {
      Issue.record("not probed")
      return
    }
    #expect(video.durationMs == 900_000)
  }

  @Test("should refuse what has no video track, or no size, rotation or length that reads")
  func probeRefusesWhatDoesNotRead() async throws {
    let audio = try file("audio.m4a")
    try await TestMedia.write(audio, frames: 0, audioSeconds: 0.5)
    let slanted = try file("slanted.mp4")
    try await TestMedia.write(
      slanted, frames: 2, transform: CGAffineTransform(rotationAngle: .pi / 4))
    let mirrored = try file("mirrored.mp4")
    try await TestMedia.write(
      mirrored, frames: 2, transform: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 320, ty: 0))

    let cases: [(String, String)] = [
      ("audio only", uri(audio)),
      ("a slanted rotation", uri(slanted)),
      ("a mirrored frame", uri(mirrored)),
      ("nothing at all", uri(folder.url.appending(path: "404.mp4"))),
    ]
    for (name, source) in cases {
      #expect(await transcoder().probe(source) == .refused(.failed), "\(name)")
    }

    // ...and what AVFoundation cannot even write: a side or a length that does not read
    #expect(
      AVFoundationVideoTranscoder.probe(
        width: nil, height: 720, rotationDegrees: 0, durationMs: 7_400) == nil)
    #expect(
      AVFoundationVideoTranscoder.probe(
        width: 1_280, height: 0, rotationDegrees: 0, durationMs: 7_400)
        == nil)
    #expect(
      AVFoundationVideoTranscoder.probe(
        width: 16_385, height: 720, rotationDegrees: 0, durationMs: 7_400)
        == nil)
    #expect(
      AVFoundationVideoTranscoder.probe(
        width: 1_280, height: 720, rotationDegrees: 0, durationMs: nil)
        == nil)
    #expect(
      AVFoundationVideoTranscoder.probe(
        width: 1_280, height: 720, rotationDegrees: 0, durationMs: 0)
        == nil)
    #expect(
      AVFoundationVideoTranscoder.probe(
        width: 1_280, height: 720, rotationDegrees: 45, durationMs: 7_400)
        == nil)
    #expect(
      AVFoundationVideoTranscoder.probe(
        width: 1_280, height: 720, rotationDegrees: 0, durationMs: 7_400)
        == VideoProbe(width: 1_280, height: 720, rotationDegrees: 0, durationMs: 7_400))
  }

  @Test("should refuse a source the retriever cannot open")
  func probeRefusesWhatDoesNotOpen() async throws {
    let garbage = try file("garbage.mp4")
    try Data(repeating: 0x5A, count: 4_096).write(to: garbage)

    #expect(await transcoder().probe(uri(garbage)) == .refused(.failed))
    #expect(
      await transcoder().probe(
        "content://media/picker/0/com.android.providers.media.photopicker/media/13")
        == .refused(.failed))
  }

  @Test("should refuse a probe it is given over 15 minutes without starting a transcode")
  func transcodeRefusesOver15Minutes() async throws {
    let output = try file("out.mp4")

    let outcome = try await transcoder().transcode(
      "content://media/1", into: output,
      video: VideoProbe(width: 1_280, height: 720, rotationDegrees: 0, durationMs: 900_001),
      quality: .standard
    ) {
      Issue.record("no checkpoint without a transcode")
    }

    #expect(outcome == .failed(.tooLong))
    #expect(!Self.exists(output))
  }

  @Test("should fail a source that is gone as no longer available, keeping no output")
  func transcodeOfAGoneSource() async throws {
    let output = try file("out.mp4")
    let probe = VideoProbe(width: 320, height: 240, rotationDegrees: 0, durationMs: 1_000)

    let gone = try await transcoder().transcode(
      uri(folder.url.appending(path: "gone.mp4")), into: output, video: probe, quality: .standard
    ) {}
    let unresolved = try await transcoder().transcode(
      "content://media/1", into: output, video: probe, quality: .standard
    ) {}

    #expect(gone == .failed(.sourceGone))
    #expect(unresolved == .failed(.sourceGone))
    #expect(!Self.exists(output))
  }

  // MARK: - Stopping a real transcode

  /// A video that takes a while to transcode, and its probe.
  private func longerInput() async throws -> (URL, VideoProbe) {
    let input = try file("input.mp4")
    try await TestMedia.write(input, width: 640, height: 480, frames: 90, audioSeconds: 3)
    return (input, VideoProbe(width: 640, height: 480, rotationDegrees: 0, durationMs: 3_000))
  }

  @Test(
    "should cancel the Transformer and delete its output when a checkpoint stops the transcode")
  func checkpointStopsTheTranscode() async throws {
    // Given - a real MP4 to transcode
    let (input, probe) = try await longerInput()
    let output = try file("out.mp4")
    let checks = OSAllocatedUnfairLock(initialState: 0)

    // When - the session ends on the third checkpoint
    await #expect(throws: TestFailure("Session not usable")) {
      _ = try await transcoder().transcode(
        uri(input), into: output, video: probe, quality: .standard
      ) {
        if checks.withLock({
          $0 += 1
          return $0
        }) == 3 {
          throw TestFailure("Session not usable")
        }
      }
    }

    // Then - the checkpoint's error goes on, and the output is gone
    #expect(checks.withLock { $0 } == 3)
    #expect(!Self.exists(output))
  }

  @Test("should cancel the Transformer and delete its output when the caller is cancelled")
  func cancellationStopsTheTranscode() async throws {
    // Given
    let (input, probe) = try await longerInput()
    let output = try file("out.mp4")
    let checks = OSAllocatedUnfairLock(initialState: 0)
    let running = transcoder()
    let source = uri(input)

    // When - the pass is cancelled while the export runs
    let transcoding = Task {
      try await running.transcode(source, into: output, video: probe, quality: .standard) {
        checks.withLock { $0 += 1 }
      }
    }
    #expect(await waitUntil(timeout: .seconds(30)) { checks.withLock { $0 } >= 3 })
    transcoding.cancel()

    // Then
    await #expect(throws: CancellationError.self) { _ = try await transcoding.value }
    #expect(!Self.exists(output))
  }

  @Test("should throw a cancellation while the source is opened, not fail it, keeping no output")
  func cancellationDuringSetup() async throws {
    // Given - a source the setup cannot open, which fails the transcode when nothing is cancelled
    let broken = try file("broken.mp4")
    try Data(repeating: 0x5A, count: 4_096).write(to: broken)
    let output = try file("out.mp4")
    let probe = VideoProbe(width: 320, height: 240, rotationDegrees: 0, durationMs: 1_000)
    let running = transcoder()
    let source = uri(broken)
    #expect(
      try await running.transcode(source, into: output, video: probe, quality: .standard) {}
        == .failed(.failed))

    // When - the caller is cancelled before the source is opened
    let cancelled = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await running.transcode(source, into: output, video: probe, quality: .standard) {}
    }

    // Then - it is thrown as a cancellation, and the output is gone
    await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
    #expect(!Self.exists(output))

    // ...and so for a source that opens, cancelled the same way
    let (input, inputProbe) = try await longerInput()
    let opened = uri(input)
    let openedOutput = try file("opened.mp4")
    let cancelledOpening = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await running.transcode(
        opened, into: openedOutput, video: inputProbe, quality: .standard
      ) {}
    }
    await #expect(throws: CancellationError.self) { _ = try await cancelledOpening.value }
    #expect(!Self.exists(openedOutput))
  }

  // MARK: - Finishing a completed export

  @Test(
    "should finish an export whose moov Media3 wrote after the samples with the moov first, and read the output back"
  )
  func finishMovesTheMoov() async throws {
    // Given - an output with its moov after its samples, as AVAssetWriter writes one
    let output = try file("out.mp4")
    try await TestMedia.write(output, width: 720, height: 1_280, frames: 2, durationMs: 10_000)
    let before = try Self.bytes(output)
    #expect(TestMp4.topLevel(before).filter { $0 != "free" } == ["ftyp", "mdat", "moov"])
    let samples = TestMp4.samples(before)

    // When
    let outcome = try await transcoder().finish(output) {}

    // Then - the moov first, every sample where it says, its times zeroed, and the size and
    // length read back
    #expect(outcome == .transcoded(width: 720, height: 1_280, durationMs: 10_000))
    let after = try Self.bytes(output)
    #expect(TestMp4.topLevel(after).filter { $0 != "free" } == ["ftyp", "moov", "mdat"])
    #expect(TestMp4.samples(after) == samples)
    #expect(TestMp4.times(after, "mvhd") == [[0, 0]])
    #expect(ContainerMetadataGuard.checkMp4(fileAt: output) == .clean)
  }

  @Test("should fail an export whose moov does not move ahead of its samples")
  func finishFailsWhatDoesNotMove() async throws {
    // Given - a box after the moov, which AVAssetWriter never writes
    let output = try file("out.mp4")
    try await TestMedia.write(output, frames: 2)
    try Data(try Self.bytes(output) + TestMp4.box("free", [UInt8](repeating: 0, count: 8)))
      .write(to: output)

    #expect(try await transcoder().finish(output) {} == .failed(.failed))
  }

  @Test("should free a metadata box an export carries, so the output the guard checks has none")
  func finishFreesMetadata() async throws {
    // Given - a udta in the track, as a writer that kept the input's metadata leaves one
    let output = try file("out.mp4")
    try await TestMedia.write(output, frames: 2)
    let bytes = TestMp4.insertInto(
      try Self.bytes(output), "moov/trak", TestMp4.container("udta", TestMp4.box("©xyz", [1, 2])))
    try Data(bytes).write(to: output)

    // When
    let outcome = try await transcoder().finish(output) {}

    // Then
    guard case .transcoded(let width, let height, _) = outcome else {
      Issue.record("\(outcome)")
      return
    }
    #expect((width, height) == (320, 240))
    #expect(!TestMp4.boxes(try Self.bytes(output)).contains { $0.type == "udta" })
    #expect(ContainerMetadataGuard.checkMp4(fileAt: output) == .clean)
  }

  @Test("should stop moving the moov when a checkpoint throws or the caller is cancelled")
  func finishStops() async throws {
    // A checkpoint that throws
    let stopped = try TestRecordings.muxMoovLast(try file("stopped.mp4"), seconds: 10, fps: 30)
    await #expect(throws: TestFailure("Session not usable")) {
      _ = try await transcoder().finish(stopped) { throw TestFailure("Session not usable") }
    }

    // A caller cancelled while the samples move, its checkpoint passing: 300 frames of 4 KiB move
    // in two pieces, and the second is not moved
    let cancelled = try TestRecordings.muxMoovLast(
      try file("cancelled.mp4"), seconds: 10, fps: 30, frameBytes: 4_096)
    let checks = OSAllocatedUnfairLock(initialState: 0)
    let running = transcoder()
    let finishing = Task {
      try await running.finish(cancelled) {
        checks.withLock { $0 += 1 }
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    await #expect(throws: CancellationError.self) { _ = try await finishing.value }
    #expect(checks.withLock { $0 } == 1)
  }

  @Test("should throw a cancellation during the read-back, not fail the export")
  func cancellationDuringReadBack() async throws {
    // Given - an export already finished once: its moov first, so finishing again moves nothing,
    // runs no checkpoint and goes straight on to the read-back
    let output = try file("out.mp4")
    try await TestMedia.write(output, width: 320, height: 240, frames: 2, durationMs: 1_000)
    let running = transcoder()
    let expected = TranscodeOutcome.transcoded(width: 320, height: 240, durationMs: 1_000)
    #expect(try await running.finish(output) {} == expected)
    #expect(try await running.finish(output) {} == expected)
    let checks = OSAllocatedUnfairLock(initialState: 0)

    // When - the caller is cancelled
    let finishing = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await running.finish(output) { checks.withLock { $0 += 1 } }
    }

    // Then - the read-back throws the cancellation, which no checkpoint saw
    await #expect(throws: CancellationError.self) { _ = try await finishing.value }
    #expect(checks.withLock { $0 } == 0)
    // ...and the read itself does too, where it reads the same file uncancelled
    #expect(try await AVFoundationVideoTranscoder.read(output) != nil)
    let reading = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await AVFoundationVideoTranscoder.read(output)
    }
    await #expect(throws: CancellationError.self) { _ = try await reading.value }
  }

  // MARK: - The first frame

  @Test("should hand over the output's first frame, and nothing when none decodes")
  func firstFrame() async throws {
    let output = try file("out.mp4")
    try await TestMedia.write(output, width: 320, height: 180, frames: 2)
    let other = try file("other.mp4")
    try Data().write(to: other)

    let frame = try #require(await transcoder().firstFrame(output))
    #expect((frame.width, frame.height) == (320, 180))
    #expect(await transcoder().firstFrame(other) == nil)
  }

  // MARK: - Errors

  @Test(
    "should call a source that is gone or not readable no longer available, and all else a failure")
  func refusalOfAnError() {
    let gone: [any Error] = [
      CocoaError(.fileReadNoSuchFile), CocoaError(.fileNoSuchFile),
      CocoaError(.fileReadNoPermission), POSIXError(.ENOENT), POSIXError(.EACCES),
      NSError(
        domain: AVFoundationErrorDomain, code: AVError.Code.unknown.rawValue,
        userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))]),
    ]
    for error in gone {
      #expect(AVFoundationVideoTranscoder.refusal(of: error) == .sourceGone, "\(error)")
    }
    #expect(AVFoundationVideoTranscoder.refusal(of: CocoaError(.fileWriteOutOfSpace)) == .failed)
    #expect(AVFoundationVideoTranscoder.refusal(of: nil) == .failed)
  }
}
