import AVFoundation
import CoreGraphics
import Foundation

/// MP4 files written by `AVAssetWriter` left to its defaults, for the media tests: H.264 frames of
/// a flat colour each, AAC silence, the transform and the metadata a test asks for. This is what a
/// phone camera's recording looks like to the transcoder, and what an `AVAssetWriter` that is not
/// told otherwise writes: every container time stamped with the clock, the moov after the samples.
enum TestMedia {
  /// What a phone camera's recording carries: its creation date, its place, the device.
  static func cameraMetadata() -> [AVMetadataItem] {
    func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
      let item = AVMutableMetadataItem()
      item.identifier = identifier
      item.value = value as NSString
      item.dataType = kCMMetadataBaseDataType_UTF8 as String
      return item
    }
    return [
      item(.commonIdentifierCreationDate, "2026-10-31T09:41:00+0100"),
      item(.quickTimeMetadataLocationISO6709, "+48.8577+002.2950/"),
      item(.commonIdentifierMake, "Apple"),
      item(.commonIdentifierModel, "iPhone 16e"),
    ]
  }

  /// Writes `url`: `frames` frames of `width` x `height` at `fps` (no video track for 0 frames),
  /// turned by `transform`; `audioSeconds` of 44.1 kHz mono silence as AAC (no audio track for 0);
  /// `metadata` on the movie. The session ends at `durationMs` when it is given, after the last
  /// frame otherwise.
  static func write(
    _ url: URL, width: Int = 320, height: Int = 240, frames: Int = 30, fps: Int = 30,
    transform: CGAffineTransform = .identity, audioSeconds: Double = 0, durationMs: Int64? = nil,
    metadata: [AVMetadataItem] = []
  ) async throws {
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    writer.metadata = metadata
    // Milliseconds, so that the length reads back as given
    if durationMs != nil { writer.movieTimeScale = 1_000 }
    var video: (AVAssetWriterInput, AVAssetWriterInputPixelBufferAdaptor)?
    if frames > 0 {
      let input = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [
          AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width,
          AVVideoHeightKey: height,
        ])
      input.transform = transform
      input.expectsMediaDataInRealTime = false
      if durationMs != nil { input.mediaTimeScale = 1_000 }
      let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
          kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
          kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
      writer.add(input)
      video = (input, adaptor)
    }
    var audio: AVAssetWriterInput?
    if audioSeconds > 0 {
      let input = AVAssetWriterInput(
        mediaType: .audio,
        outputSettings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
          AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000,
        ])
      input.expectsMediaDataInRealTime = false
      writer.add(input)
      audio = input
    }
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)

    // Both tracks at once, as the writer interleaves them: it holds one back while it waits for
    // the other
    var frame = 0
    var audioWritten = 0
    let audioTotal = Int(audioSeconds * 44_100)
    var videoDone = video == nil
    var audioDone = audio == nil
    while !videoDone || !audioDone {
      var appended = false
      if let (input, adaptor) = video, !videoDone, input.isReadyForMoreMediaData {
        let last = durationMs.flatMap {
          frames > 1 && frame == frames - 1 ? lastFrameTime($0, fps) : nil
        }
        let time = last ?? CMTime(value: CMTimeValue(frame), timescale: Int32(fps))
        guard adaptor.append(try pixelBuffer(adaptor, level: frame * 8), withPresentationTime: time)
        else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        frame += 1
        appended = true
        if frame == frames {
          input.markAsFinished()
          videoDone = true
        }
      }
      if let input = audio, !audioDone, input.isReadyForMoreMediaData {
        let count = min(4_410, audioTotal - audioWritten)
        guard input.append(try silence(count: count, at: audioWritten)) else {
          throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
        audioWritten += count
        appended = true
        if audioWritten >= audioTotal {
          input.markAsFinished()
          audioDone = true
        }
      }
      if !appended { try await Task.sleep(for: .milliseconds(1)) }
    }
    if let durationMs {
      writer.endSession(atSourceTime: CMTime(value: durationMs, timescale: 1_000))
    }
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
  }

  /// The last frame of a video `durationMs` long at `fps`: one frame's time before its end.
  private static func lastFrameTime(_ durationMs: Int64, _ fps: Int) -> CMTime {
    CMTime(value: durationMs * Int64(fps) / 1_000 - 1, timescale: Int32(fps))
  }

  private static func pixelBuffer(_ adaptor: AVAssetWriterInputPixelBufferAdaptor, level: Int)
    throws -> CVPixelBuffer
  {
    var buffer: CVPixelBuffer?
    guard let pool = adaptor.pixelBufferPool,
      CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer
    else { throw CocoaError(.fileWriteUnknown) }
    CVPixelBufferLockBaseAddress(buffer, [])
    memset(
      CVPixelBufferGetBaseAddress(buffer), Int32(level % 256), CVPixelBufferGetDataSize(buffer))
    CVPixelBufferUnlockBaseAddress(buffer, [])
    return buffer
  }

  private static func silence(count: Int, at position: Int) throws -> CMSampleBuffer {
    var description = AudioStreamBasicDescription(
      mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
      mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
      mBitsPerChannel: 16, mReserved: 0)
    var format: CMAudioFormatDescription?
    var block: CMBlockBuffer?
    var sample: CMSampleBuffer?
    guard
      CMAudioFormatDescriptionCreate(
        allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0,
        magicCookie: nil, extensions: nil, formatDescriptionOut: &format) == noErr,
      let format,
      CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil,
        customBlockSource: nil, offsetToData: 0, dataLength: count * 2,
        flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
      let block,
      CMBlockBufferFillDataBytes(
        with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: count * 2) == noErr,
      CMAudioSampleBufferCreateWithPacketDescriptions(
        allocator: nil, dataBuffer: block, dataReady: true, makeDataReadyCallback: nil,
        refcon: nil, formatDescription: format, sampleCount: count,
        presentationTimeStamp: CMTime(value: CMTimeValue(position), timescale: 44_100),
        packetDescriptions: nil, sampleBufferOut: &sample) == noErr,
      let sample
    else { throw CocoaError(.fileWriteUnknown) }
    return sample
  }
}
