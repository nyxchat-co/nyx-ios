import Testing

@testable import NyxDesignSystem

@Suite
struct UnitFractionTests {
  @Test(
    "should hold a value to 0 through 1 and map NaN to 0",
    arguments: [
      (Float.nan, Float(0)), (Float(-0.5), Float(0)), (Float(0), Float(0)),
      (Float(0.25), Float(0.25)),
      (Float(1), Float(1)), (Float(3), Float(1)), (Float.infinity, Float(1)),
      (-Float.infinity, Float(0)),
    ] as [(Float, Float)])
  func clamps(input: Float, expected: Float) {
    #expect(unitFraction(input) == expected)
  }

  @Test(
    "should give 0 for a part over a zero, negative or non-finite whole",
    arguments: [
      (Float(0), Float(0), Float(0)), (5, 0, 0), (5, -1, 0), (5, .nan, 0), (5, .infinity, 0),
      (.nan, 10, 0), (2, 4, 0.5), (8, 4, 1), (-2, 4, 0),
    ])
  func ratios(part: Float, whole: Float, expected: Float) {
    #expect(unitFraction(part, over: whole) == expected)
  }

  @Test("should read a position over a zero duration as no progress")
  func playbackWithoutDuration() {
    let playback = PlaybackUi(attachmentId: "a", isPlaying: false, positionMs: 0, durationMs: 0)

    #expect(playback.progress == 0)
  }

  @Test("should read an all-zero waveform as minimum levels")
  func silentWaveform() {
    #expect(fitWaveform(Array(repeating: 0, count: 80), bars: 40) == Array(repeating: 0, count: 40))
  }
}
