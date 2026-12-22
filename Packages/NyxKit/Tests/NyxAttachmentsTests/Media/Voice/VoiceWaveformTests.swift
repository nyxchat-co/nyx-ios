import Testing

@testable import NyxAttachments

/// The port of nyx-android's `VoiceWaveformTest` (`docs/protocols/attachments.md`, "On the device",
/// `waveform`): one peak per window of PCM, taken while recording, then reduced to 1 to 100 bytes
/// sampled evenly, each byte the loudest window of its share.
struct VoiceWaveformTests {
  private static let rate = 16_000

  /// 50 ms at 16 kHz.
  private static let window = rate / VoiceWaveform.windowsPerSecond

  // MARK: - The peaks

  @Test("should keep the loudest sample of each window as a byte from 0 to 255")
  func loudestOfEachWindow() {
    // Given - three windows: full scale (negative), half scale, silence
    var waveform = VoiceWaveform(sampleRate: Self.rate)
    var samples = [Int16](repeating: 0, count: 3 * Self.window)
    samples[10] = Int16.min
    samples[11] = 12_000
    samples[Self.window + 400] = 16_384
    samples[Self.window + 401] = -100

    // When
    waveform.add(samples, count: samples.count)

    // Then
    #expect(waveform.bytes() == [255, 127, 0])
  }

  @Test("should carry a window across reads and keep the last one even when it is short")
  func windowAcrossReads() {
    // Given - one and a half windows, read in uneven pieces
    var waveform = VoiceWaveform(sampleRate: Self.rate)
    var first = [Int16](repeating: 0, count: Self.window / 2)
    first[0] = 8_192
    var second = [Int16](repeating: 0, count: Self.window)
    second[Self.window - 1] = 32_767

    // When
    waveform.add(first, count: first.count)
    waveform.add(second, count: second.count)

    // Then - the first window ends inside the second read, the second is half full
    #expect(waveform.bytes() == [63, 254])
  }

  @Test("should read only the samples it is given")
  func onlyTheGivenSamples() {
    var waveform = VoiceWaveform(sampleRate: Self.rate)
    var samples = [Int16](repeating: 0, count: Self.window)
    samples[5] = 32_767

    waveform.add(samples, count: 5)

    #expect(waveform.bytes() == [0])
  }

  @Test("should have no bytes before any sample")
  func noBytesBeforeAnySample() {
    #expect(VoiceWaveform(sampleRate: Self.rate).bytes().isEmpty)
  }

  // MARK: - The reduction

  @Test("should keep up to 100 peaks as they are")
  func keepsUpTo100() {
    for count in [1, 2, 37, 100] {
      let peaks = (0..<count).map { (index: Int) -> UInt8 in UInt8(truncatingIfNeeded: index * 7) }

      #expect(VoiceWaveform.reduce(peaks, count: count) == peaks, "\(count) peaks")
    }
  }

  @Test("should reduce more than 100 peaks to 100, each the loudest of an even share")
  func reducesToAnEvenShare() {
    // Given - 250 windows: each byte covers two or three of them
    var peaks = [UInt8](repeating: 10, count: 250)
    peaks[0] = 50
    peaks[124] = 90
    peaks[249] = 200

    // When
    let reduced = VoiceWaveform.reduce(peaks, count: peaks.count)

    // Then - window i lands in byte i * 100 / 250
    #expect(reduced.count == 100)
    #expect(reduced[0] == 50)
    #expect(reduced[49] == 90)
    #expect(reduced[99] == 200)
    #expect(reduced.filter { $0 == 10 }.count == 97)
  }

  @Test("should give every byte the same share of windows when they divide evenly")
  func sameShareWhenEven() {
    // Given - 300 windows rising in steps of three, so each share's loudest is its last
    let peaks = (0..<300).map { (index: Int) -> UInt8 in UInt8(index / 3 * 2 + index % 3) }

    // When
    let reduced = VoiceWaveform.reduce(peaks, count: peaks.count)

    // Then
    let expected = (0..<100).map { (index: Int) -> UInt8 in UInt8(index * 2 + 2) }
    #expect(reduced == expected)
  }

  @Test("should hand out at most 100 bytes from a long recording")
  func atMost100() {
    // Given - 10 seconds of 200 windows
    var waveform = VoiceWaveform(sampleRate: Self.rate)
    let second = [Int16](repeating: 1_000, count: Self.rate)
    for _ in 0..<10 { waveform.add(second, count: second.count) }

    // When / Then
    #expect(waveform.bytes().count == 100)
  }
}
