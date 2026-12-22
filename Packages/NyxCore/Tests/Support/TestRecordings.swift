import Foundation

/// Recordings muxed as the transcoder's encoders feed its muxer: an H.264 track of numbered access
/// units at a camera's uneven timestamps and an AAC track of numbered frames, interleaved. Each
/// sample's bytes are its own, so a sample read from the wrong place shows.
///
/// The port of nyx-android's test `data/attachments/media/TestRecordings.kt`. Android feeds the
/// samples to Media3's own muxers, which iOS does not have, so `Muxer` writes the layouts the tests
/// take from Media3 1.11.1's `Mp4Writer` itself: the samples of each track gathered into a chunk
/// once they span more than a second (its `INTERLEAVE_DURATION_US`), each access unit with a
/// 4-byte length in place of its start code (its `AnnexBToAvccConverter`), every chunk offset in a
/// `co64`, every time zero, and the 400 000 bytes it reserves for the moov in the streamable
/// layout (its `DEFAULT_MOOV_BOX_SIZE_BYTES`). The jitter comes from `SeededRandom`, not from
/// Kotlin's `Random(seed = 7)`, so the timestamps differ from Android's within the same bounds.
public enum TestRecordings {
  /// What Media3's streamable layout reserves after the ftyp for the moov.
  public static let moovReserve = 400_000

  /// AAC-LC's 1 024 samples a frame at 48 kHz, in microseconds.
  private static func aacFrameTimeUs(_ frame: Int) -> Int64 {
    Int64(frame) * 1_024 * 1_000_000 / 48_000
  }

  /// How many AAC frames `mux` writes alongside `seconds` of `fps` video.
  public static func audioFrames(seconds: Int, fps: Int) -> Int {
    guard let lastVideoUs = videoTimesUs(seconds: seconds, fps: fps).last else { return 0 }
    var frames = 0
    while aacFrameTimeUs(frames) <= lastVideoUs { frames += 1 }
    return frames
  }

  /// `seconds` of `fps` video and its audio through `muxer`: one key frame a second, each frame at
  /// its period plus up to 2 ms, as a camera's timestamps come, and `frameBytes` of filler after
  /// each frame's number.
  private static func mux(_ muxer: Muxer, seconds: Int, fps: Int, frameBytes: Int = 0) {
    var audioFrame = 0
    for (frame, timeUs) in videoTimesUs(seconds: seconds, fps: fps).enumerated() {
      let keyFrame = frame % fps == 0
      let unit =
        [keyFrame ? 0x65 : 0x41] + numbered(frame)
        + [UInt8](repeating: 0x5A, count: frameBytes)
      muxer.write(.video, unit, timeUs: timeUs, keyFrame: keyFrame)
      while aacFrameTimeUs(audioFrame) <= timeUs {
        muxer.write(.audio, [0x21] + numbered(audioFrame), timeUs: aacFrameTimeUs(audioFrame))
        audioFrame += 1
      }
    }
  }

  /// `seconds` of `fps` video in the transcoder's streamable layout into `url`: ftyp, then the
  /// moov in its reserve with the rest of the reserve as a zeroed `free` box, then the mdat; or,
  /// for a moov that outgrows the reserve, ftyp, the whole reserve as a zeroed `free` box, the
  /// mdat, then the moov.
  @discardableResult
  public static func muxStreamable(_ url: URL, seconds: Int, fps: Int) throws -> URL {
    let muxer = Muxer()
    mux(muxer, seconds: seconds, fps: fps)
    let ftyp = TestMp4.ftyp()
    let mdat = muxer.mdat()
    let moov = muxer.moov(samplesStart: Int64(ftyp.count + moovReserve + mdat.headerSize))
    let file =
      moov.count + 8 <= moovReserve
      ? ftyp + moov + free(moovReserve - moov.count) + mdat.bytes
      : ftyp + free(moovReserve) + mdat.bytes + moov
    try Data(file).write(to: url)
    return url
  }

  /// `seconds` of `fps` video with the moov after the samples into `url`, as Media3's plain
  /// `Mp4Muxer` writes it with the streamable layout off: ftyp, a zeroed `free` box of
  /// `freeAfterFtyp` bytes when that is not 0, the mdat, then the moov.
  @discardableResult
  public static func muxMoovLast(
    _ url: URL,
    seconds: Int,
    fps: Int,
    freeAfterFtyp: Int = 0,
    frameBytes: Int = 0
  ) throws -> URL {
    let muxer = Muxer()
    mux(muxer, seconds: seconds, fps: fps, frameBytes: frameBytes)
    let head = TestMp4.ftyp() + (freeAfterFtyp > 0 ? free(freeAfterFtyp) : [])
    let mdat = muxer.mdat()
    let moov = muxer.moov(samplesStart: Int64(head.count + mdat.headerSize))
    try Data(head + mdat.bytes + moov).write(to: url)
    return url
  }

  /// Each frame's presentation time: its period, plus a jitter of up to 2 ms that never reorders
  /// two frames.
  private static func videoTimesUs(seconds: Int, fps: Int) -> [Int64] {
    var random = SeededRandom(seed: 7)
    return (0..<seconds * fps).map { frame in
      Int64(frame) * 1_000_000 / Int64(fps) + Int64(random.int(in: 0..<2_000))
    }
  }

  /// `index` in three bytes with the top bit set: no zero byte, so no start code inside an access
  /// unit.
  private static func numbered(_ index: Int) -> [UInt8] {
    [
      UInt8(0x80 | (index >> 14 & 0x7F)), UInt8(0x80 | (index >> 7 & 0x7F)),
      UInt8(0x80 | (index & 0x7F)),
    ]
  }

  /// A zeroed `free` box of `size` bytes, its header included.
  private static func free(_ size: Int) -> [UInt8] {
    TestMp4.box("free", TestMp4.zeros(size - 8))
  }
}

/// The tracks `TestRecordings` writes, in Media3's track order.
private enum Track: Int, CaseIterable {
  case video
  case audio

  /// Units a second of the track's `mdhd` and `stts`.
  var timescale: Int64 {
    switch self {
    case .video: 10_000
    case .audio: 48_000
    }
  }
}

/// The parts of Media3's `Mp4Writer` the recordings need: pending samples per track, written into
/// the mdat as one chunk once they span more than a second, and the moov that indexes them.
private final class Muxer {
  private struct Sample {
    let bytes: [UInt8]
    let timeUs: Int64
    let keyFrame: Bool
  }

  private struct Chunk {
    let track: Track
    /// Where the chunk starts in the mdat's payload.
    let start: Int
    let samples: Int
  }

  private static let interleaveUs: Int64 = 1_000_000

  private var pending: [Track: [Sample]] = [:]
  private var written: [Track: [Sample]] = [:]
  private var chunks: [Chunk] = []
  private var payload: [UInt8] = []

  /// Takes `unit`, an access unit without its start code, or an AAC frame.
  func write(_ track: Track, _ unit: [UInt8], timeUs: Int64, keyFrame: Bool = true) {
    // An access unit's 4-byte start code becomes its length
    let bytes = track == .video ? TestMp4.int(unit.count) + unit : unit
    pending[track, default: []].append(Sample(bytes: bytes, timeUs: timeUs, keyFrame: keyFrame))
    for track in Track.allCases {
      guard let samples = pending[track], samples.count > 2,
        let first = samples.first, let last = samples.last,
        last.timeUs - first.timeUs > Self.interleaveUs
      else { continue }
      flush(track)
    }
  }

  /// The mdat, with a 64-bit size, once every pending sample is in it.
  func mdat() -> (bytes: [UInt8], headerSize: Int) {
    for track in Track.allCases { flush(track) }
    return (TestMp4.largeMdat(payload), 16)
  }

  /// The moov of every sample written, for an mdat whose payload starts at `samplesStart`.
  func moov(samplesStart: Int64) -> [UInt8] {
    let traks = Track.allCases.map { trak($0, samplesStart: samplesStart) }
    return TestMp4.box("moov", TestMp4.mvhd() + traks.flatMap { $0 })
  }

  private func flush(_ track: Track) {
    guard let samples = pending[track], !samples.isEmpty else { return }
    chunks.append(Chunk(track: track, start: payload.count, samples: samples.count))
    for sample in samples { payload += sample.bytes }
    written[track, default: []] += samples
    pending[track] = []
  }

  private func trak(_ track: Track, samplesStart: Int64) -> [UInt8] {
    let samples = written[track] ?? []
    let units = samples.map { $0.timeUs * track.timescale / 1_000_000 }
    // Each sample lasts until the next one; the last as long as the one before it
    var durations = zip(units, units.dropFirst()).map { Int($1 - $0) }
    durations.append(durations.last ?? 0)
    let trackChunks = chunks.filter { $0.track == track }

    let durationRuns = runs(durations)
    var stbl = stsd(track)
    stbl += table(
      "stts", count: durationRuns.count,
      durationRuns.flatMap { TestMp4.int($0.count) + TestMp4.int($0.value) })
    if track == .video {
      let keyFrames = samples.indices.filter { samples[$0].keyFrame }
      stbl += table("stss", count: keyFrames.count, keyFrames.flatMap { TestMp4.int($0 + 1) })
    }
    stbl += TestMp4.fullBox(
      "stsz", 0,
      TestMp4.int(0) + TestMp4.int(samples.count) + samples.flatMap { TestMp4.int($0.bytes.count) })
    // First chunk (from 1) and samples per chunk, a new entry where the count changes
    var stsc: [(first: Int, samples: Int)] = []
    for (index, chunk) in trackChunks.enumerated() where stsc.last?.samples != chunk.samples {
      stsc.append((index + 1, chunk.samples))
    }
    stbl += table(
      "stsc", count: stsc.count,
      stsc.flatMap { TestMp4.int($0.first) + TestMp4.int($0.samples) + TestMp4.int(1) })
    stbl += table(
      "co64", count: trackChunks.count,
      trackChunks.flatMap { TestMp4.long(samplesStart + Int64($0.start)) })

    let duration = durations.reduce(0, +)
    let mdhd = TestMp4.fullBox(
      "mdhd", 0,
      TestMp4.zeros(8) + TestMp4.int(Int(track.timescale)) + TestMp4.int(duration) + [
        0x55, 0xC4, 0, 0,
      ])
    let (handler, name) = track == .video ? ("vide", "VideoHandle\0") : ("soun", "SoundHandle\0")
    let hdlr = TestMp4.fullBox(
      "hdlr", 0, TestMp4.int(0) + Array(handler.utf8) + TestMp4.zeros(12) + Array(name.utf8))
    let header =
      track == .video
      ? TestMp4.fullBox("vmhd", 0, TestMp4.zeros(8), flags: 1)
      : TestMp4.fullBox("smhd", 0, TestMp4.zeros(4))
    let dinf = TestMp4.container(
      "dinf", TestMp4.fullBox("dref", 0, TestMp4.int(1) + TestMp4.fullBox("url ", 0, [], flags: 1)))
    return TestMp4.container(
      "trak",
      TestMp4.tkhd(trackId: track.rawValue + 1),
      TestMp4.container(
        "mdia", mdhd, hdlr, TestMp4.container("minf", header, dinf, TestMp4.box("stbl", stbl))))
  }

  private func stsd(_ track: Track) -> [UInt8] {
    TestMp4.fullBox("stsd", 0, TestMp4.int(1) + (track == .video ? TestMp4.avc1() : TestMp4.mp4a()))
  }

  /// A full box of version 0 whose fields are `count`, then `entries`.
  private func table(_ type: String, count: Int, _ entries: [UInt8]) -> [UInt8] {
    TestMp4.fullBox(type, 0, TestMp4.int(count) + entries)
  }

  /// `values` as runs of equal values, in order: what `stts` stores.
  private func runs(_ values: [Int]) -> [(count: Int, value: Int)] {
    var runs: [(count: Int, value: Int)] = []
    for value in values {
      if let last = runs.last, last.value == value {
        runs[runs.count - 1].count += 1
      } else {
        runs.append((1, value))
      }
    }
    return runs
  }
}
