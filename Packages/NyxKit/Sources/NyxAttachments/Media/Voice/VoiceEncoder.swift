import AVFoundation
import Foundation

/// Where a `VoiceEncoder` hands what it produced.
protocol EncodedAudioSink: AnyObject {
  /// The AAC AudioSpecificConfig (`csd-0`), once, before the first frame.
  func onConfig(_ config: [UInt8]) throws

  /// One AAC access unit, `frame`, starting at `presentationTimeUs`. The bytes are the encoder's
  /// again once this returns.
  func onFrame(_ frame: UnsafeRawBufferPointer, presentationTimeUs: Int64) throws
}

/// The voice note's encoder (`docs/protocols/attachments.md`, "On the device"): AAC-LC at
/// `VoiceEncoding.bitRate` over mono 16-bit PCM. `AudioConverterVoiceEncoder` outside tests. One
/// encoder encodes one recording, from one thread.
protocol VoiceEncoder: AnyObject {
  /// Starts encoding PCM recorded at `sampleRate`.
  func start(sampleRate: Int) throws

  /// Encodes the first `count` samples of `samples`, the first of them at `presentationTimeUs`,
  /// into `sink`.
  func encode(_ samples: [Int16], count: Int, presentationTimeUs: Int64, sink: any EncodedAudioSink)
    throws

  /// Ends the stream at `presentationTimeUs` and hands `sink` everything still inside.
  func finish(presentationTimeUs: Int64, sink: any EncodedAudioSink) throws

  /// Frees the encoder, whether or not it finished; nothing else may be called after it.
  func release()
}

/// The voice note's codec parameters.
enum VoiceEncoding {
  /// 32 kbit/s.
  static let bitRate = 32_000

  /// The PCM frames of one AAC-LC access unit.
  static let framesPerPacket = 1_024
}

/// Why a voice encoder stopped. The description names the case only.
enum VoiceEncoderError: Error, Equatable, Sendable, CustomStringConvertible {
  /// Called before `start(sampleRate:)` or after `release()`: Android's "Encoder not started".
  case notStarted
  /// No AAC-LC encoder for the rate and the bit rate.
  case noEncoder
  /// The converter failed.
  case failed
  /// The encoder handed over no AudioSpecificConfig before a frame.
  case noConfiguration

  var description: String {
    switch self {
    case .notStarted: "Encoder not started"
    case .noEncoder: "No AAC encoder"
    case .failed: "Encoder failed"
    case .noConfiguration: "A frame before the configuration"
    }
  }
}

/// `VoiceEncoder` over `AVAudioConverter`'s AAC-LC encoder, the port of nyx-android's
/// `MediaCodecVoiceEncoder`: each `encode` hands the samples to the converter and takes every frame
/// that is ready; `finish` ends the stream and takes the rest. The AudioSpecificConfig comes from
/// the converter's magic cookie, an MPEG-4 `ES_Descriptor` whose DecoderSpecificInfo it is.
///
/// Each frame's time is the stream's first sample's time plus 1 024 samples for each frame before
/// it, at the input's rate: the converter, unlike `MediaCodec`, hands frames without times.
final class AudioConverterVoiceEncoder: VoiceEncoder {
  private var converter: AVAudioConverter?
  private var inputFormat: AVAudioFormat?
  private var sampleRate = 0
  private var configSent = false
  private var firstTimeUs: Int64?
  private var framesOut: Int64 = 0

  /// The format the encoder writes, once started: for the tests.
  var outputFormat: AVAudioFormat? { converter?.outputFormat }

  /// The bit rate the encoder was set to, once started: for the tests.
  var bitRate: Int? { converter.map { $0.bitRate } }

  func start(sampleRate: Int) throws {
    self.sampleRate = sampleRate
    var description = AudioStreamBasicDescription(
      mSampleRate: Double(sampleRate), mFormatID: kAudioFormatMPEG4AAC,
      mFormatFlags: UInt32(MPEG4ObjectID.AAC_LC.rawValue), mBytesPerPacket: 0,
      mFramesPerPacket: UInt32(VoiceEncoding.framesPerPacket), mBytesPerFrame: 0,
      mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
    guard
      let input = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate), channels: 1,
        interleaved: true),
      let output = AVAudioFormat(streamDescription: &description),
      let converter = AVAudioConverter(from: input, to: output),
      converter.applicableEncodeBitRates?.contains(NSNumber(value: VoiceEncoding.bitRate)) == true
    else { throw VoiceEncoderError.noEncoder }
    converter.bitRate = VoiceEncoding.bitRate
    inputFormat = input
    self.converter = converter
  }

  func encode(
    _ samples: [Int16], count: Int, presentationTimeUs: Int64, sink: any EncodedAudioSink
  ) throws {
    guard let converter, let inputFormat else { throw VoiceEncoderError.notStarted }
    guard count > 0 else { return }
    if firstTimeUs == nil { firstTimeUs = presentationTimeUs }
    guard let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: UInt32(count)),
      let channel = buffer.int16ChannelData
    else { throw VoiceEncoderError.failed }
    try samples.withUnsafeBufferPointer { source in
      guard let base = source.baseAddress, source.count >= count else {
        throw VoiceEncoderError.failed
      }
      channel[0].update(from: base, count: count)
    }
    buffer.frameLength = UInt32(count)
    defer { channel[0].update(repeating: 0, count: count) }
    try convert(converter, buffer, frames: count, endOfStream: false, sink: sink)
  }

  func finish(presentationTimeUs: Int64, sink: any EncodedAudioSink) throws {
    guard let converter else { throw VoiceEncoderError.notStarted }
    if firstTimeUs == nil { firstTimeUs = presentationTimeUs }
    try convert(converter, nil, frames: 0, endOfStream: true, sink: sink)
  }

  func release() {
    converter = nil
    inputFormat = nil
  }

  /// Hands `buffer` to the converter, then `endOfStream` or no more data, and every frame it
  /// gives to `sink`.
  private func convert(
    _ converter: AVAudioConverter, _ buffer: AVAudioPCMBuffer?, frames: Int, endOfStream: Bool,
    sink: any EncodedAudioSink
  ) throws {
    let feed = ConverterFeed(buffer, endOfStream: endOfStream)
    while true {
      let output = AVAudioCompressedBuffer(
        format: converter.outputFormat,
        packetCapacity: AVAudioPacketCount(frames / VoiceEncoding.framesPerPacket + 8),
        maximumPacketSize: max(converter.maximumOutputPacketSize, 1))
      var error: NSError?
      let status = converter.convert(to: output, error: &error) { _, inputStatus in
        feed.next(inputStatus)
      }
      if status == .error { throw VoiceEncoderError.failed }
      try hand(output, converter, to: sink)
      if status != .haveData { return }
    }
  }

  /// Hands `sink` the configuration, the first time, and each frame of `output`.
  private func hand(
    _ output: AVAudioCompressedBuffer, _ converter: AVAudioConverter, to sink: any EncodedAudioSink
  ) throws {
    guard output.packetCount > 0, let descriptions = output.packetDescriptions else { return }
    if !configSent {
      guard let cookie = converter.magicCookie,
        let config = Self.audioSpecificConfig(fromCookie: [UInt8](cookie)), !config.isEmpty
      else { throw VoiceEncoderError.noConfiguration }
      configSent = true
      try sink.onConfig(config)
    }
    let base = UnsafeRawPointer(output.data)
    for index in 0..<Int(output.packetCount) {
      let description = descriptions[index]
      let frame = UnsafeRawBufferPointer(
        start: base + Int(description.mStartOffset), count: Int(description.mDataByteSize))
      let time =
        (firstTimeUs ?? 0) + framesOut * Int64(VoiceEncoding.framesPerPacket) * 1_000_000
        / Int64(sampleRate)
      try sink.onFrame(frame, presentationTimeUs: time)
      framesOut += 1
    }
  }

  /// The DecoderSpecificInfo (tag 5) of the `ES_Descriptor` (tag 3) in `cookie`, through its
  /// DecoderConfigDescriptor (tag 4); nil when the cookie is not one.
  static func audioSpecificConfig(fromCookie cookie: [UInt8]) -> [UInt8]? {
    var reader = DescriptorReader(cookie)
    guard let es = reader.descriptor(tag: 0x03) else { return nil }
    // ES_ID, then the flags; this encoder sets none of the optional fields
    var inner = DescriptorReader(es)
    guard inner.skip(3), let config = inner.descriptor(tag: 0x04) else { return nil }
    // objectTypeIndication, streamType, bufferSizeDB, maxBitrate, avgBitrate
    var decoder = DescriptorReader(config)
    guard decoder.skip(13) else { return nil }
    return decoder.descriptor(tag: 0x05)
  }

  /// Reads MPEG-4 descriptors (ISO/IEC 14496-1 §8.3.3): a tag, then a length of 7 bits per byte
  /// with the high bit set on every byte but the last.
  private struct DescriptorReader {
    private let bytes: [UInt8]
    private var position = 0

    init(_ bytes: [UInt8]) {
      self.bytes = bytes
    }

    mutating func skip(_ count: Int) -> Bool {
      guard position + count <= bytes.count else { return false }
      position += count
      return true
    }

    /// The payload of the next descriptor when it has `tag`; nil otherwise.
    mutating func descriptor(tag: UInt8) -> [UInt8]? {
      guard position < bytes.count, bytes[position] == tag else { return nil }
      position += 1
      var length = 0
      for _ in 0..<4 {
        guard position < bytes.count else { return nil }
        let byte = bytes[position]
        position += 1
        length = length << 7 | Int(byte & 0x7F)
        if byte & 0x80 == 0 { break }
      }
      guard position + length <= bytes.count else { return nil }
      defer { position += length }
      return Array(bytes[position..<position + length])
    }
  }
}

/// What an `AVAudioConverter` input block hands over in one `convert` call: `buffer` once, then
/// the end of the stream or no data for now.
///
/// `@unchecked Sendable`: the converter calls the block synchronously, inside `convert`, on the
/// calling thread, so the buffer is read and cleared by one thread at a time.
final class ConverterFeed: @unchecked Sendable {
  private var buffer: AVAudioBuffer?
  private let endOfStream: Bool

  init(_ buffer: AVAudioBuffer?, endOfStream: Bool) {
    self.buffer = buffer
    self.endOfStream = endOfStream
  }

  func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
    if let buffer {
      self.buffer = nil
      status.pointee = .haveData
      return buffer
    }
    status.pointee = endOfStream ? .endOfStream : .noDataNow
    return nil
  }
}
