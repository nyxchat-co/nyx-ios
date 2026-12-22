/// The waveform of a voice note (`docs/protocols/attachments.md`, "On the device", `waveform`),
/// taken from the PCM while it is recorded, so nothing is decoded afterwards: the loudest sample of
/// each window of 1 / `windowsPerSecond` s, as a byte from 0 (silence) to 255 (full scale).
/// `bytes()` reduces the windows to at most `maxBytes`.
///
/// Half an hour comes to 36 000 windows, one byte each. Not thread-safe: the recording loop alone
/// feeds it.
struct VoiceWaveform {
  /// The most a descriptor's `waveform` holds.
  static let maxBytes = 100

  /// 50 ms windows.
  static let windowsPerSecond = 20

  /// `|Int16.min|`: full scale.
  private static let fullScale = 32_768

  private let windowSize: Int
  private var peaks: [UInt8] = []
  private var windowPeak = 0
  private var windowFilled = 0

  init(sampleRate: Int) {
    windowSize = max(1, sampleRate / Self.windowsPerSecond)
  }

  /// Takes the first `count` samples of `samples`.
  mutating func add(_ samples: [Int16], count: Int) {
    for index in 0..<count {
      let level = abs(Int(samples[index]))
      if level > windowPeak { windowPeak = level }
      windowFilled += 1
      if windowFilled == windowSize {
        peaks.append(Self.byte(of: windowPeak))
        windowPeak = 0
        windowFilled = 0
      }
    }
  }

  /// Every window so far, the last one even when it is short, reduced to at most `maxBytes`;
  /// empty before any sample.
  func bytes() -> [UInt8] {
    let all = windowFilled > 0 ? peaks + [Self.byte(of: windowPeak)] : peaks
    return Self.reduce(all, count: all.count)
  }

  /// The first `count` of `peaks`, or, when there are more than `max`, `max` bytes sampled
  /// evenly: byte `i` is the loudest of the windows from `i · count / max` up to
  /// `(i + 1) · count / max`, so every window counts and a short peak is never lost.
  static func reduce(_ peaks: [UInt8], count: Int, max: Int = maxBytes) -> [UInt8] {
    if count <= max { return Array(peaks.prefix(count)) }
    return (0..<max).map { bucket in
      let from = bucket * count / max
      let to = (bucket + 1) * count / max
      return peaks[from..<to].max() ?? 0
    }
  }

  /// `level`, from 0 to 32 768, as 0 to 255.
  private static func byte(of level: Int) -> UInt8 {
    UInt8(level * 255 / fullScale)
  }
}
