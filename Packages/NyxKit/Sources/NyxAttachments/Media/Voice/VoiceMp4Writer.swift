import Foundation

/// Writes one AAC track into `file` as an MP4 with the moov at the end and every container time
/// zero, and nothing else: no `udta`, `meta` or `uuid` box, no `free` box, no edit list. The port
/// of nyx-android's `VoiceMp4Writer`, which drives Media3's `Mp4Muxer` with exactly one metadata
/// entry, `Mp4TimestampData(0, 0)`, and the moov at the end. iOS has no muxer that writes no clock
/// (`AVAssetWriter` stamps mvhd, tkhd and mdhd with the time it writes), so the boxes are written
/// here, field by field (ISO/IEC 14496-12, 14496-14), as Media3 lays them out: `ftyp`, `mdat`, then
/// `moov` with one `trak` and its sample tables.
///
/// The track's time scale is the sample rate; each sample lasts until the next one's time, and the
/// last as long as the one before it (1 024 samples for the first). Samples go into chunks of one
/// second each. The track is added when the encoder hands over its configuration. Samples are
/// copied as they are written, so the encoder's buffer is free again at once, and written to the
/// file in pieces of `flushBytes`.
final class VoiceMp4Writer: EncodedAudioSink {
  /// How many sample bytes are held before they go to the file.
  static let flushBytes = 64 * 1_024

  /// How many frames were written.
  private(set) var frames = 0

  private let handle: FileHandle
  private let sampleRate: Int
  private var config: [UInt8]?
  private var pending = Data()
  private var mdatStart: UInt64 = 0
  private var written: UInt64 = 0
  private var sizes: [UInt32] = []
  private var timesUs: [Int64] = []
  private var chunkOffsets: [UInt64] = []
  private var chunkSampleCounts: [Int] = []
  private var chunkStartUs: Int64 = 0
  private var closed = false

  /// Creates `file` and writes the `ftyp` and the start of the `mdat`.
  init(file: URL, sampleRate: Int) throws {
    guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil)
    else { throw CocoaError(.fileWriteUnknown) }
    handle = try FileHandle(forWritingTo: file)
    self.sampleRate = sampleRate
    do {
      let ftyp = Self.ftyp()
      // The mdat's size is set at the end
      try handle.write(contentsOf: Data(ftyp + Self.int32(0) + Self.type("mdat")))
      mdatStart = UInt64(ftyp.count)
      written = mdatStart + 8
    } catch {
      try? handle.close()
      throw error
    }
  }

  func onConfig(_ config: [UInt8]) throws {
    guard self.config == nil else { throw VoiceMp4WriterError.configuredTwice }
    self.config = config
  }

  func onFrame(_ frame: UnsafeRawBufferPointer, presentationTimeUs: Int64) throws {
    guard config != nil else { throw VoiceMp4WriterError.notConfigured }
    guard !closed else { throw VoiceMp4WriterError.closed }
    if chunkSampleCounts.isEmpty || presentationTimeUs - chunkStartUs >= Self.chunkDurationUs {
      chunkOffsets.append(written + UInt64(pending.count))
      chunkSampleCounts.append(0)
      chunkStartUs = presentationTimeUs
    }
    chunkSampleCounts[chunkSampleCounts.count - 1] += 1
    pending.append(contentsOf: frame)
    sizes.append(UInt32(frame.count))
    timesUs.append(presentationTimeUs)
    frames += 1
    if pending.count >= Self.flushBytes { try flush() }
  }

  /// Writes the rest of the samples and the moov, and closes the file.
  func close() throws {
    if closed { return }
    closed = true
    defer { try? handle.close() }
    try flush()
    let mdatSize = written - mdatStart
    guard mdatSize <= UInt64(UInt32.max) else { throw VoiceMp4WriterError.tooLarge }
    try handle.seek(toOffset: mdatStart)
    try handle.write(contentsOf: Data(Self.int32(UInt32(mdatSize))))
    try handle.seek(toOffset: written)
    try handle.write(contentsOf: Data(moov()))
  }

  /// `close()` for a recording that failed: whatever it throws is dropped with the file.
  func closeQuietly() {
    do {
      try close()
    } catch {
      // The file is deleted next
    }
  }

  private func flush() throws {
    guard !pending.isEmpty else { return }
    try handle.write(contentsOf: pending)
    written += UInt64(pending.count)
    pending.removeAll(keepingCapacity: true)
  }

  // MARK: - The moov

  private func moov() -> [UInt8] {
    let durations = sampleDurations()
    let mediaDuration = durations.reduce(UInt64(0)) { $0 + UInt64($1) }
    let movieDuration = mediaDuration * UInt64(Self.movieTimeScale) / UInt64(sampleRate)
    return Self.box(
      "moov",
      mvhd(duration: movieDuration),
      Self.box(
        "trak",
        tkhd(duration: movieDuration),
        Self.box(
          "mdia",
          mdhd(duration: mediaDuration),
          Self.hdlr(),
          Self.box(
            "minf",
            Self.fullBox("smhd", 0, 0, Self.int16(0) + Self.int16(0)),
            Self.box(
              "dinf",
              Self.fullBox("dref", 0, 0, Self.int32(1) + Self.fullBox("url ", 0, 1, []))),
            Self.box(
              "stbl", stsd(), stts(durations), stsc(), stsz(), stco())))))
  }

  /// Each sample's duration in the media's time scale: the step to the next sample's time, and
  /// the one before it for the last.
  private func sampleDurations() -> [UInt32] {
    let ticks = timesUs.map { $0 * Int64(sampleRate) / 1_000_000 }
    var durations: [UInt32] = []
    durations.reserveCapacity(ticks.count)
    for index in ticks.indices {
      if index + 1 < ticks.count {
        durations.append(UInt32(clamping: max(0, ticks[index + 1] - ticks[index])))
      } else {
        durations.append(durations.last ?? UInt32(VoiceEncoding.framesPerPacket))
      }
    }
    return durations
  }

  private func mvhd(duration: UInt64) -> [UInt8] {
    Self.fullBox(
      "mvhd", 0, 0,
      Self.int32(0) + Self.int32(0) + Self.int32(UInt32(Self.movieTimeScale))
        + Self.int32(UInt32(clamping: duration)) + Self.int32(0x0001_0000) + Self.int16(0x0100)
        + Self.zeros(10) + Self.unityMatrix + Self.zeros(24) + Self.int32(2))
  }

  private func tkhd(duration: UInt64) -> [UInt8] {
    // Enabled, in the movie
    Self.fullBox(
      "tkhd", 0, 0x000003,
      Self.int32(0) + Self.int32(0) + Self.int32(1) + Self.int32(0)
        + Self.int32(UInt32(clamping: duration)) + Self.zeros(8) + Self.int16(0) + Self.int16(0)
        + Self.int16(0x0100) + Self.int16(0) + Self.unityMatrix + Self.int32(0) + Self.int32(0))
  }

  private func mdhd(duration: UInt64) -> [UInt8] {
    Self.fullBox(
      "mdhd", 0, 0,
      Self.int32(0) + Self.int32(0) + Self.int32(UInt32(sampleRate))
        + Self.int32(UInt32(clamping: duration)) + Self.int16(Self.undetermined) + Self.int16(0))
  }

  private func stsd() -> [UInt8] {
    let config = self.config ?? []
    let decoderSpecificInfo = Self.descriptor(0x05, config)
    let decoderConfig = Self.descriptor(
      0x04,
      [Self.objectTypeAac, Self.streamTypeAudio] + Self.int24(Self.bufferSizeDB)
        + Self.int32(UInt32(VoiceEncoding.bitRate)) + Self.int32(UInt32(VoiceEncoding.bitRate))
        + decoderSpecificInfo)
    let es = Self.descriptor(
      0x03, Self.int16(0) + [0] + decoderConfig + Self.descriptor(0x06, [0x02]))
    let mp4a = Self.box(
      "mp4a",
      // The sample entry: reserved, data_reference_index; version 0 of the audio fields
      Self.zeros(6) + Self.int16(1) + Self.zeros(8) + Self.int16(1) + Self.int16(16)
        + Self.int16(0) + Self.int16(0) + Self.int32(UInt32(sampleRate) << 16),
      Self.fullBox("esds", 0, 0, es))
    return Self.fullBox("stsd", 0, 0, Self.int32(1) + mp4a)
  }

  private func stts(_ durations: [UInt32]) -> [UInt8] {
    var runs: [(count: UInt32, duration: UInt32)] = []
    for duration in durations {
      if let last = runs.last, last.duration == duration {
        runs[runs.count - 1].count += 1
      } else {
        runs.append((1, duration))
      }
    }
    return Self.fullBox(
      "stts", 0, 0,
      Self.int32(UInt32(runs.count))
        + runs.flatMap { Self.int32($0.count) + Self.int32($0.duration) })
  }

  private func stsc() -> [UInt8] {
    var runs: [(firstChunk: Int, samples: Int)] = []
    for (index, count) in chunkSampleCounts.enumerated() where runs.last?.samples != count {
      runs.append((index + 1, count))
    }
    return Self.fullBox(
      "stsc", 0, 0,
      Self.int32(UInt32(runs.count))
        + runs.flatMap {
          Self.int32(UInt32($0.firstChunk)) + Self.int32(UInt32($0.samples)) + Self.int32(1)
        })
  }

  private func stsz() -> [UInt8] {
    Self.fullBox(
      "stsz", 0, 0, Self.int32(0) + Self.int32(UInt32(sizes.count)) + sizes.flatMap(Self.int32))
  }

  private func stco() -> [UInt8] {
    Self.fullBox(
      "stco", 0, 0,
      Self.int32(UInt32(chunkOffsets.count))
        + chunkOffsets.flatMap { Self.int32(UInt32(clamping: $0)) })
  }

  // MARK: - Boxes

  /// The movie's time scale: milliseconds.
  private static let movieTimeScale = 1_000

  /// A new chunk starts every second of audio.
  private static let chunkDurationUs: Int64 = 1_000_000

  /// `und`, ISO 639-2/T packed into 15 bits.
  private static let undetermined: UInt16 = 0x55C4

  /// MPEG-4 Audio (ISO/IEC 14496-1, Table 5).
  private static let objectTypeAac: UInt8 = 0x40

  /// An audio stream, the upstream flag clear and the reserved bit set.
  private static let streamTypeAudio: UInt8 = 0x15

  /// The decoder's buffer: one AAC-LC frame of one channel at most, 6 144 bits.
  private static let bufferSizeDB: UInt32 = 768

  private static let unityMatrix: [UInt8] =
    int32(0x0001_0000) + int32(0) + int32(0) + int32(0) + int32(0x0001_0000) + int32(0)
    + int32(0) + int32(0) + int32(0x4000_0000)

  /// The brands Media3's `Mp4Muxer` writes.
  private static func ftyp() -> [UInt8] {
    box("ftyp", type("isom") + int32(0x0002_0000) + type("isom") + type("iso2") + type("mp41"))
  }

  private static func hdlr() -> [UInt8] {
    fullBox(
      "hdlr", 0, 0,
      int32(0) + type("soun") + zeros(12) + Array("SoundHandle".utf8) + [0])
  }

  private static func box(_ type: String, _ children: [UInt8]...) -> [UInt8] {
    let payload = children.flatMap { $0 }
    return int32(UInt32(8 + payload.count)) + self.type(type) + payload
  }

  private static func fullBox(_ type: String, _ version: UInt8, _ flags: UInt32, _ fields: [UInt8])
    -> [UInt8]
  {
    box(type, [version] + int24(flags) + fields)
  }

  /// An MPEG-4 descriptor with its length in one byte, as every one here is shorter than 128.
  private static func descriptor(_ tag: UInt8, _ payload: [UInt8]) -> [UInt8] {
    [tag, UInt8(payload.count)] + payload
  }

  private static func type(_ name: String) -> [UInt8] { Array(name.utf8) }

  private static func int32(_ value: UInt32) -> [UInt8] {
    [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
  }

  private static func int24(_ value: UInt32) -> [UInt8] {
    [UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
  }

  private static func int16(_ value: UInt16) -> [UInt8] {
    [UInt8(value >> 8), UInt8(value & 0xFF)]
  }

  private static func zeros(_ count: Int) -> [UInt8] {
    [UInt8](repeating: 0, count: count)
  }
}

/// Why `VoiceMp4Writer` refused a call. The description names the case only.
enum VoiceMp4WriterError: Error, Equatable, Sendable, CustomStringConvertible {
  case configuredTwice
  case notConfigured
  case closed
  case tooLarge

  var description: String {
    switch self {
    case .configuredTwice: "Configured twice"
    case .notConfigured: "A frame before the configuration"
    case .closed: "Writer closed"
    case .tooLarge: "Voice note too large"
    }
  }
}
