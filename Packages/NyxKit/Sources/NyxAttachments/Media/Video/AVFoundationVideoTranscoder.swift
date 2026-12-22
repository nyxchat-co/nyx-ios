import AVFoundation
import CoreGraphics
import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxNetwork
import os

/// `VideoTranscoder` over `AVAssetReader` and `AVAssetWriter` (`docs/protocols/attachments.md`, "On
/// the device", the video row): the port of nyx-android's `TransformerVideoTranscoder`, which runs
/// Media3 Transformer.
///
/// - **The probe** loads the first video track's natural size and preferred transform and the
///   asset's duration, which decodes no frame. More than `VideoTranscoderLimits.maxDurationMs` is
///   refused there, before anything is transcoded.
/// - **Video.** H.264, the long edge as it is shown at most `VideoTranscoderLimits.maxLongEdge`
///   px (`MediaQuality.hd`: `MediaEncodings.hdVideoLongEdge`), never scaled up
///   (`outputSize(_:_:)`). A video composition applies the input's rotation to
///   the frames and scales them, so the output's frames are upright and its track carries no
///   turn. The bitrate fits the length into 95 MiB (`videoBitRate(_:_:)`). Every frame is decoded
///   and encoded again, so no sample of the original is ever copied through. The composition
///   renders BT.709, which brings an HDR input down to SDR, so it never comes out as HEVC or HDR.
///   The composition's frame duration is one frame at the input's nominal frame rate, at least 1
///   and at most 60 fps (`frameDuration(nominalFrameRate:)`).
/// - **Audio.** The first audio track, decoded and encoded again as AAC-LC at `audioBitRate`, mono
///   or stereo as the input is, at its rate when it is 44.1 or 48 kHz and at 44.1 kHz otherwise.
/// - **The container.** `AVAssetWriter` with no metadata, the moov after the samples. It stamps
///   mvhd, tkhd and mdhd with the time it writes, so `finish(_:checkpoint:)` zeroes them
///   (`Mp4TimeScrubber`), moves the moov ahead of the samples in place (`Mp4MoovFirst`), so that
///   a receiver plays every output while it downloads, and checks the result with
///   `ContainerMetadataGuard`.
/// - **Running.** While the export runs, and while its moov is moved, the caller's checkpoint runs,
///   every `pollInterval` and before each piece of the samples moves; a checkpoint that throws, or
///   a cancellation of the caller, cancels the reader and the writer or stops the move, and the
///   output file is deleted. A cancellation while the source is opened or the output read back is
///   thrown as `CancellationError` too, never turned into a failure. A writer that failed is seen
///   at the same poll, as its inputs are never ready again, and fails the export. A failure, an
///   output whose moov cannot be moved, one the guard refuses, or one that does not read back
///   deletes it too. The result's size and length are read back from the output.
///
/// Nothing here logs a URI, a size, a length or a value of the media: a failure by its error's
/// domain and code only.
public final class AVFoundationVideoTranscoder: VideoTranscoder {
  /// AAC-LC's bitrate.
  static let audioBitRate = 128_000

  /// The most a `MediaQuality.standard` video gets, whatever its length: plenty for 720p, and a
  /// short clip stays small.
  static let maxVideoBitRate = 3_000_000

  /// What video and audio together may come to, so that padding keeps it within 100 MiB
  ///.
  static let budgetBytes: Int64 = 95 * 1_024 * 1_024

  /// Kept back from `budgetBytes` for the container: the moov and the box headers.
  static let containerReserveBytes: Int64 = 2 * 1_024 * 1_024

  /// The share of what is left for the video that it is asked for, in percent: room for an
  /// encoder that overshoots.
  private static let rateControlPercent: Int64 = 90

  /// How often a running transcode runs the caller's checkpoint.
  static let defaultPollInterval: Duration = .milliseconds(500)

  /// A side the descriptor can carry.
  private static let maxSide = 16_384

  /// The highest frame rate the output gets.
  private static let maxFrameRate: Float = 60

  private let resolve: @Sendable (String) -> URL?
  private let pollInterval: Duration
  private let log = NyxLog(.attachments)

  /// `resolve` turns a source URI into the file it names, nil for one it cannot.
  init(
    resolve: @escaping @Sendable (String) -> URL? = AVFoundationVideoTranscoder.fileURL,
    pollInterval: Duration = AVFoundationVideoTranscoder.defaultPollInterval
  ) {
    self.resolve = resolve
    self.pollInterval = pollInterval
  }

  /// The transcoder of the app, reading `file://` sources.
  public convenience init() {
    self.init(resolve: Self.fileURL)
  }

  /// The transcoder of the app, reading `file://` sources, the in-app camera's, and the picked
  /// sources `resolvePick` turns into the file that holds them (nil for one it does not hold).
  public convenience init(resolvePick: @escaping @Sendable (String) -> URL?) {
    self.init(resolve: { source in Self.fileURL(source) ?? resolvePick(source) })
  }

  /// The file a `file://` source URI names, its path as it is written after the scheme, as
  /// `CameraVideos` writes it; nil for any other.
  static func fileURL(_ source: String) -> URL? {
    guard source.hasPrefix(CameraVideos.scheme) else { return nil }
    let path = String(source.dropFirst(CameraVideos.scheme.count))
    guard path.hasPrefix("/") else { return nil }
    return URL(filePath: path, directoryHint: .notDirectory)
  }

  public func probe(_ source: String) async -> VideoProbeOutcome {
    guard let url = resolve(source), let video = try? await Self.read(url) else {
      return .refused(.failed)
    }
    return video.durationMs > VideoTranscoderLimits.maxDurationMs
      ? .refused(.tooLong) : .probed(video)
  }

  public func transcode(
    _ source: String, into output: URL, video: VideoProbe, quality: MediaQuality,
    checkpoint: @escaping @Sendable () throws -> Void
  ) async throws -> TranscodeOutcome {
    if video.durationMs > VideoTranscoderLimits.maxDurationMs { return .failed(.tooLong) }
    if video.durationMs < 1 { return .failed(.failed) }
    var kept = false
    defer { if !kept { try? FileManager.default.removeItem(at: output) } }
    guard let url = resolve(source) else { return .failed(.sourceGone) }
    if url.isFileURL && !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
      return .failed(.sourceGone)
    }
    if let failure = try await export(
      url, into: output, video: video, quality: quality, checkpoint: checkpoint)
    {
      return .failed(failure)
    }
    try Task.checkCancellation()
    try checkpoint()
    let outcome = try await finish(output, checkpoint: checkpoint)
    if case .transcoded = outcome { kept = true }
    return outcome
  }

  /// What a completed export into `output` comes to: its times zeroed and its metadata boxes
  /// freed (`Mp4TimeScrubber`), its moov moved ahead of its samples (`Mp4MoovFirst`),
  /// `checkpoint` and a cancellation of the caller stopping the move, the guard's check, then its
  /// size and length, read back. One that does not scrub, whose moov cannot be moved, that the
  /// guard refuses, or that does not read back, fails; the caller deletes `output` unless it is
  /// `.transcoded`. A cancellation of the caller during the read-back is thrown, not a failure.
  func finish(_ output: URL, checkpoint: @escaping @Sendable () throws -> Void) async throws
    -> TranscodeOutcome
  {
    guard (try? Mp4TimeScrubber.scrub(fileAt: output)) == true else {
      log.warning("Video not transcoded: its times do not scrub")
      return .failed(.failed)
    }
    var stoppedBy: (any Error)?
    let moovFirst: Bool
    do {
      moovFirst = try Mp4MoovFirst.moveMoovFirst(
        fileAt: output,
        checkpoint: {
          do {
            try Task.checkCancellation()
            try checkpoint()
          } catch {
            stoppedBy = error
            throw error
          }
        })
    } catch {
      if let stoppedBy { throw stoppedBy }
      moovFirst = false
    }
    if !moovFirst {
      log.warning("Video not transcoded: its moov does not move ahead of the samples")
      return .failed(.failed)
    }
    if case .rejected(let found) = ContainerMetadataGuard.checkMp4(fileAt: output) {
      log.error("Video carries \(found)")
      return .failed(.failed)
    }
    guard let written = try await Self.read(output) else { return .failed(.failed) }
    // An input whose header understated its length
    if written.durationMs > VideoTranscoderLimits.maxDurationMs { return .failed(.tooLong) }
    return .transcoded(
      width: written.displayWidth, height: written.displayHeight, durationMs: written.durationMs)
  }

  public func firstFrame(_ video: URL) async -> CGImage? {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = .zero
    return try? await generator.image(at: .zero).image
  }

  // MARK: - The export

  /// How one export ended.
  private enum ExportEnd: Sendable {
    case completed
    case failed(VideoRefusal)
  }

  /// Runs one export of `url` into `output`: nil once it completed, or why it failed. A
  /// checkpoint that throws, or the caller's cancellation, cancels it and goes on; a cancellation
  /// while the source is opened, before anything starts, goes on as `CancellationError` too.
  private func export(
    _ url: URL, into output: URL, video: VideoProbe, quality: MediaQuality,
    checkpoint: @Sendable () throws -> Void
  ) async throws -> VideoRefusal? {
    let export: Export
    do {
      export = try await Export.make(url, output: output, video: video, quality: quality)
    } catch {
      // A load the cancellation broke off may throw an error of its own, or none at all
      try Task.checkCancellation()
      if error is CancellationError { throw error }
      log.warning("Video not transcoded: \(Self.code(of: error))")
      return Self.refusal(of: error)
    }
    // Nothing has started yet: the reader and the writer are let go of unstarted
    try Task.checkCancellation()
    export.start()
    do {
      while true {
        switch try await Self.end(of: export.ended, within: pollInterval) {
        case .completed: return nil
        case .failed(let reason):
          if let error = export.error {
            log.warning("Video not transcoded: \(Self.code(of: error))")
          }
          return reason
        case nil:
          export.stopIfWriterFailed()
          try checkpoint()
        }
      }
    } catch {
      // Stopped: the pumps end at once, then the reader and the writer are cancelled, and the
      // writer has let go of the output before it is deleted
      export.cancel()
      await Self.settle(export.ended)
      throw error
    }
  }

  /// Waits for `ended`, also in a task that is cancelled.
  private static func settle(_ ended: AsyncOneShot<ExportEnd>) async {
    _ = await Task { try? await ended.value() }.value
  }

  /// What `ended` comes to within `interval`; nil when it does not.
  private static func end(of ended: AsyncOneShot<ExportEnd>, within interval: Duration)
    async throws -> ExportEnd?
  {
    try await withThrowingTaskGroup(of: ExportEnd?.self) { group in
      group.addTask { try await ended.value() }
      group.addTask {
        try await Task.sleep(for: interval)
        return nil
      }
      defer { group.cancelAll() }
      return try await group.next() ?? nil
    }
  }

  /// A reader of the source, a writer of the output, and the pumps between them.
  ///
  /// The reader and the writer are started here and stopped or finished in one place, once every
  /// pump has stopped touching them, so no cancel runs beside a read or an append.
  ///
  /// `@unchecked Sendable`: the reader and the writer are touched by `start()`, by the pumps on
  /// their own serial queues, and by the one block that runs once the pumps are done; the writer's
  /// status, which is thread safe, also by `stopIfWriterFailed()`.
  private final class Export: @unchecked Sendable {
    let ended = AsyncOneShot<ExportEnd>()
    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let pumps: SamplePumps
    private let errorState = OSAllocatedUnfairLock<(any Error)?>(initialState: nil)

    private init(reader: AVAssetReader, writer: AVAssetWriter, pumps: [SamplePump]) {
      self.reader = reader
      self.writer = writer
      self.pumps = SamplePumps(pumps)
    }

    /// What the reader or the writer failed with, for the log.
    var error: (any Error)? { errorState.withLock { $0 } }

    static func make(_ url: URL, output: URL, video: VideoProbe, quality: MediaQuality)
      async throws -> Export
    {
      let asset = AVURLAsset(url: url)
      guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
        throw TranscodeSetupError.noVideoTrack
      }
      let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
      let duration = try await asset.load(.duration)
      let (naturalSize, transform, frameRate) = try await videoTrack.load(
        .naturalSize, .preferredTransform, .nominalFrameRate)
      let (width, height) = AVFoundationVideoTranscoder.outputSize(video, quality)
      let reader = try AVAssetReader(asset: asset)
      let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
      writer.shouldOptimizeForNetworkUse = false
      writer.metadata = []

      let videoOutput = AVAssetReaderVideoCompositionOutput(
        videoTracks: [videoTrack],
        videoSettings: [
          kCVPixelBufferPixelFormatTypeKey as String:
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
      videoOutput.videoComposition = composition(
        videoTrack, naturalSize: naturalSize, transform: transform, frameRate: frameRate,
        duration: duration, width: width, height: height)
      videoOutput.alwaysCopiesSampleData = false
      let videoInput = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [
          AVVideoCodecKey: AVVideoCodecType.h264,
          AVVideoWidthKey: width,
          AVVideoHeightKey: height,
          AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: try videoBitRate(video.durationMs, quality),
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
          ],
          AVVideoColorPropertiesKey: bt709,
        ])
      videoInput.expectsMediaDataInRealTime = false
      guard reader.canAdd(videoOutput), writer.canAdd(videoInput) else {
        throw TranscodeSetupError.notSupported
      }
      reader.add(videoOutput)
      writer.add(videoInput)
      var pumps = [
        SamplePump(source: videoOutput, sink: videoInput, label: "VideoTranscoder.video")
      ]

      if let audioTrack {
        let (channels, sampleRate) = try await audioFormat(audioTrack)
        let audioOutput = AVAssetReaderTrackOutput(
          track: audioTrack,
          outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
          ])
        audioOutput.alwaysCopiesSampleData = false
        let audioInput = AVAssetWriterInput(
          mediaType: .audio,
          outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: audioBitRate,
          ])
        audioInput.expectsMediaDataInRealTime = false
        guard reader.canAdd(audioOutput), writer.canAdd(audioInput) else {
          throw TranscodeSetupError.notSupported
        }
        reader.add(audioOutput)
        writer.add(audioInput)
        pumps.append(
          SamplePump(source: audioOutput, sink: audioInput, label: "VideoTranscoder.audio"))
      }
      return Export(reader: reader, writer: writer, pumps: pumps)
    }

    /// Starts reading and writing; `ended` completes once every pump finished and the writer
    /// wrote the file, or once one of them failed.
    func start() {
      guard reader.startReading() else {
        fail(reader.error, refusal: AVFoundationVideoTranscoder.refusal(of: reader.error))
        return
      }
      guard writer.startWriting() else {
        reader.cancelReading()
        fail(writer.error, refusal: .failed)
        return
      }
      writer.startSession(atSourceTime: .zero)
      pumps.run { [self] in
        if reader.status == .failed {
          writer.cancelWriting()
          fail(reader.error, refusal: AVFoundationVideoTranscoder.refusal(of: reader.error))
          return
        }
        if pumps.stopped || writer.status == .failed {
          if reader.status == .reading { reader.cancelReading() }
          writer.cancelWriting()
          fail(writer.error, refusal: .failed)
          return
        }
        writer.finishWriting { [self] in
          if writer.status == .completed {
            _ = ended.complete(.completed)
          } else {
            fail(writer.error, refusal: .failed)
          }
        }
      }
    }

    /// Ends the pumps at once; `ended` completes once the reader and the writer are cancelled.
    func cancel() {
      pumps.stop()
    }

    /// Ends the pumps once the writer failed, as `cancel()` does: the inputs of a failed writer
    /// are never ready again, so a pump that waits for one would wait for good.
    func stopIfWriterFailed() {
      if writer.status == .failed { pumps.stop() }
    }

    private func fail(_ error: (any Error)?, refusal: VideoRefusal) {
      errorState.withLock { $0 = error }
      _ = ended.complete(.failed(refusal))
    }

    /// The composition that turns the frames upright and scales them to `width` x `height`, in
    /// BT.709, over the whole of `duration`.
    private static func composition(
      _ track: AVAssetTrack, naturalSize: CGSize, transform: CGAffineTransform, frameRate: Float,
      duration: CMTime, width: Int, height: Int
    ) -> AVVideoComposition {
      let shown = CGRect(origin: .zero, size: naturalSize).applying(transform)
      let placed =
        transform
        .concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY))
        .concatenating(
          CGAffineTransform(
            scaleX: CGFloat(width) / shown.width, y: CGFloat(height) / shown.height))
      let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
      layer.setTransform(placed, at: .zero)
      let instruction = AVMutableVideoCompositionInstruction()
      instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
      instruction.layerInstructions = [layer]
      let composition = AVMutableVideoComposition()
      composition.renderSize = CGSize(width: width, height: height)
      composition.frameDuration = frameDuration(nominalFrameRate: frameRate)
      composition.instructions = [instruction]
      composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
      composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
      composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
      return composition
    }

    /// The output's channel count, one or two, and rate, 44.1 or 48 kHz.
    private static func audioFormat(_ track: AVAssetTrack) async throws -> (Int, Double) {
      let descriptions = try await track.load(.formatDescriptions)
      let stream = descriptions.first.flatMap {
        CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee
      }
      let channels = min(max(Int(stream?.mChannelsPerFrame ?? 2), 1), 2)
      let rate = stream?.mSampleRate ?? 0
      return (channels, rate == 48_000 || rate == 44_100 ? rate : 44_100)
    }

    private static let bt709: [String: String] = [
      AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
      AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
      AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
    ]
  }

  /// Why an export did not start. The description names the case only.
  private enum TranscodeSetupError: Error, CustomStringConvertible {
    case noVideoTrack
    case notSupported

    var description: String {
      switch self {
      case .noVideoTrack: "No video track"
      case .notSupported: "Settings not supported"
      }
    }
  }

  // MARK: - Reading a video

  /// What the asset at `url` reads as; nil when it has no video track with a size, a rotation and
  /// a length that read.
  ///
  /// - Throws: `CancellationError` when the caller is cancelled, whatever the loads came to.
  static func read(_ url: URL) async throws -> VideoProbe? {
    let asset = AVURLAsset(url: url)
    do {
      let track = try await asset.loadTracks(withMediaType: .video).first
      try Task.checkCancellation()
      guard let track else { return nil }
      let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
      let duration = try await asset.load(.duration)
      try Task.checkCancellation()
      return probe(
        width: Int(exactly: size.width.rounded()), height: Int(exactly: size.height.rounded()),
        rotationDegrees: rotationDegrees(of: transform), durationMs: milliseconds(duration))
    } catch {
      // A load the cancellation broke off may throw an error of its own
      try Task.checkCancellation()
      if error is CancellationError { throw error }
      // A source that does not open, or that AVFoundation does not read
      return nil
    }
  }

  /// The probe of these values; nil when one is missing or outside what a descriptor carries:
  /// nyx-android's checks on what `MediaMetadataRetriever` read.
  static func probe(width: Int?, height: Int?, rotationDegrees: Int?, durationMs: Int64?)
    -> VideoProbe?
  {
    guard let width, let height, let durationMs, let rotationDegrees,
      (1...maxSide).contains(width), (1...maxSide).contains(height), durationMs >= 1,
      [0, 90, 180, 270].contains(rotationDegrees)
    else { return nil }
    return VideoProbe(
      width: width, height: height, rotationDegrees: rotationDegrees, durationMs: durationMs)
  }

  /// The clockwise quarter turns `transform` gives the frame, in degrees; nil for one that is not
  /// a whole quarter turn, or that mirrors or scales the frame.
  static func rotationDegrees(of transform: CGAffineTransform) -> Int? {
    switch (transform.a, transform.b, transform.c, transform.d) {
    case (1, 0, 0, 1): 0
    case (0, 1, -1, 0): 90
    case (-1, 0, 0, -1): 180
    case (0, -1, 1, 0): 270
    default: nil
    }
  }

  /// `time` in whole milliseconds, rounded; nil for a time that is not a number.
  private static func milliseconds(_ time: CMTime) -> Int64? {
    guard time.isNumeric else { return nil }
    return CMTimeConvertScale(time, timescale: 1_000, method: .roundHalfAwayFromZero).value
  }

  // MARK: - Settings

  /// The video bitrate of a `durationMs` long input: what `budgetBytes`, less the container's
  /// reserve, leaves per second once the audio is paid for, `rateControlPercent` of it, and at
  /// most the ceiling of `quality` (`maxVideoBitRate`, or the `MediaQuality.hd` level's higher
  /// one). At `standard` a clip up to about four minutes gets the ceiling, at `hd` one up to about
  /// two; at 15 minutes either comes to about 665 kbit/s, since the budget decides there.
  ///
  /// - Throws: `VideoBitRateError` for a length the transcoder does not take.
  static func videoBitRate(_ durationMs: Int64, _ quality: MediaQuality) throws -> Int {
    guard (1...VideoTranscoderLimits.maxDurationMs).contains(durationMs) else {
      throw VideoBitRateError()
    }
    let perSecond = (budgetBytes - containerReserveBytes) * 8 * 1_000 / durationMs
    let video = (perSecond - Int64(audioBitRate)) * rateControlPercent / 100
    return Int(min(video, Int64(MediaEncodings.video(quality).maxBitRate)))
  }

  /// The output's width and height as it is shown: `video`'s, its rotation applied, with the long
  /// edge brought to at most the one of `quality` (`VideoTranscoderLimits.maxLongEdge`, or the
  /// `MediaQuality.hd` level's longer one) and never up, each side then down to an even number,
  /// as encoders want, and at least 2.
  static func outputSize(_ video: VideoProbe, _ quality: MediaQuality) -> (Int, Int) {
    let (width, height) = MediaGeometry.fitLongEdge(
      video.displayWidth, video.displayHeight, MediaEncodings.video(quality).maxLongEdge)
    return (even(width), even(height))
  }

  /// `side` down to an even number, at least 2.
  private static func even(_ side: Int) -> Int { max(2, side & ~1) }

  /// One frame of the composition at a `nominalFrameRate` input: at least 1 fps and at most
  /// `maxFrameRate`, 30 fps for a rate that is not above 0. A slideshow, or one picture over
  /// sound, can have a rate under 0.5 fps, which would round to a timescale of 0: a duration that
  /// is not positive, which `AVAssetReaderVideoCompositionOutput` raises on.
  static func frameDuration(nominalFrameRate: Float) -> CMTime {
    let rate = nominalFrameRate > 0 ? min(max(nominalFrameRate, 1), maxFrameRate) : 30
    return CMTime(value: 1, timescale: CMTimeScale(rate.rounded()))
  }

  // MARK: - Errors

  /// A source gone or no longer readable is "Source no longer available"; everything else fails
  /// the item.
  static func refusal(of error: (any Error)?) -> VideoRefusal {
    var current = error.map { $0 as NSError }
    while let error = current {
      switch (error.domain, error.code) {
      case (NSCocoaErrorDomain, NSFileReadNoSuchFileError),
        (NSCocoaErrorDomain, NSFileNoSuchFileError),
        (NSCocoaErrorDomain, NSFileReadNoPermissionError),
        (NSPOSIXErrorDomain, Int(ENOENT)), (NSPOSIXErrorDomain, Int(EACCES)):
        return .sourceGone
      default:
        current = error.userInfo[NSUnderlyingErrorKey] as? NSError
      }
    }
    return .failed
  }

  /// `error` as its domain and code, which name no source.
  private static func code(of error: any Error) -> String {
    if let setup = error as? TranscodeSetupError { return setup.description }
    let error = error as NSError
    return "\(error.domain) \(error.code)"
  }
}

/// A length `AVFoundationVideoTranscoder.videoBitRate(_:)` does not take: Android's
/// `IllegalArgumentException("Not a length the transcoder takes")`.
struct VideoBitRateError: Error, Equatable, Sendable, CustomStringConvertible {
  var description: String { "Not a length the transcoder takes" }
}
