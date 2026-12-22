import AVFoundation
import Testing

@testable import NyxAttachments

/// The port of nyx-android's `MediaCodecVoiceEncoderTest` against `AudioConverterVoiceEncoder`
/// and the platform's own AAC encoder (`docs/protocols/attachments.md`, "On the device"): AAC-LC at
/// 32 kbit/s, mono, at the microphone's rate; the configuration comes once, before the frames;
/// every frame goes to the sink with its time, up to the end of the stream.
///
/// Android drives a fake codec that turns each input buffer into one fixed frame, and checks the
/// bytes each input buffer held; `AVAudioConverter` takes the samples as one buffer per call and
/// gives real AAC frames of 1 024 samples each, so the frames are counted and timed from that, and
/// the configuration is the AudioSpecificConfig of AAC-LC, 16 kHz, mono.
struct AudioConverterVoiceEncoderTests {
  private static let rate = 16_000

  /// AAC-LC, 16 kHz, mono.
  private static let config: [UInt8] = [0x14, 0x08]

  /// The samples the encoder primes the stream with, which come out as frames too.
  private static let priming = 2_112

  @Test("should ask for AAC-LC at 32 kbit per second, mono, at the microphone's rate")
  func asksForAacLc() throws {
    // When
    let encoder = AudioConverterVoiceEncoder()
    try encoder.start(sampleRate: Self.rate)
    defer { encoder.release() }

    // Then
    let format = try #require(encoder.outputFormat)
    let description = format.streamDescription.pointee
    #expect(description.mFormatID == kAudioFormatMPEG4AAC)
    #expect(description.mFormatFlags == UInt32(MPEG4ObjectID.AAC_LC.rawValue))
    #expect(format.sampleRate == Double(Self.rate))
    #expect(format.channelCount == 1)
    #expect(encoder.bitRate == 32_000)
  }

  @Test(
    "should hand over the configuration once, then each frame with its time, up to the end of the stream"
  )
  func configurationThenFrames() throws {
    // Given - 5 000 samples in two calls
    let samples = (0..<5_000).map { (index: Int) -> Int16 in
      Int16(truncatingIfNeeded: index * 13 - 20_000)
    }
    let encoder = AudioConverterVoiceEncoder()
    try encoder.start(sampleRate: Self.rate)
    let sink = RecordingSink()

    // When
    try encoder.encode(Array(samples[0..<3_000]), count: 3_000, presentationTimeUs: 0, sink: sink)
    try encoder.encode(
      Array(samples[3_000..<5_000]), count: 2_000, presentationTimeUs: 187_500, sink: sink)
    try encoder.finish(presentationTimeUs: 312_500, sink: sink)
    encoder.release()

    // Then - the configuration came once, before the frames
    #expect(sink.configs == [Self.config])
    #expect(sink.events.first == "config")

    // ...a frame for each 1 024 samples, the priming and the last short one included, each at
    // the time of its first sample, none of them empty or over an AAC-LC frame's 768 bytes
    let frames = (5_000 + Self.priming + 1_023) / 1_024
    #expect(sink.frames.count == frames)
    let times = (0..<frames).map { (frame: Int) -> Int64 in Int64(frame) * 64_000 }
    #expect(sink.frames.map(\.1) == times)
    #expect(sink.frames.allSatisfy { (1...768).contains($0.0.count) })
  }

  @Test("should refuse to encode once released")
  func refusesOnceReleased() throws {
    let encoder = AudioConverterVoiceEncoder()
    try encoder.start(sampleRate: Self.rate)
    encoder.release()

    #expect(throws: VoiceEncoderError.notStarted) {
      try encoder.encode(
        [Int16](repeating: 0, count: 10), count: 10, presentationTimeUs: 0, sink: RecordingSink())
    }
    encoder.release()
  }

  @Test(
    "should read the AudioSpecificConfig out of the converter's ES_Descriptor, and nothing else")
  func readsTheCookie() {
    // The cookie the converter hands over for AAC-LC at 16 kHz, mono
    let cookie: [UInt8] = [
      3, 128, 128, 128, 34, 0, 0, 0, 4, 128, 128, 128, 20, 64, 20, 0, 24, 0, 0, 0, 20, 160, 0, 0,
      125, 0, 5, 128, 128, 128, 2, 20, 8, 6, 128, 128, 128, 1, 2,
    ]

    #expect(AudioConverterVoiceEncoder.audioSpecificConfig(fromCookie: cookie) == Self.config)
    #expect(AudioConverterVoiceEncoder.audioSpecificConfig(fromCookie: [5, 2, 20, 8]) == nil)
    #expect(
      AudioConverterVoiceEncoder.audioSpecificConfig(fromCookie: Array(cookie.prefix(30))) == nil)
    #expect(AudioConverterVoiceEncoder.audioSpecificConfig(fromCookie: []) == nil)
  }

  private final class RecordingSink: EncodedAudioSink {
    var events: [String] = []
    var configs: [[UInt8]] = []
    var frames: [([UInt8], Int64)] = []

    func onConfig(_ config: [UInt8]) throws {
      events.append("config")
      configs.append(config)
    }

    func onFrame(_ frame: UnsafeRawBufferPointer, presentationTimeUs: Int64) throws {
      events.append("frame")
      frames.append(([UInt8](frame), presentationTimeUs))
    }
  }
}
