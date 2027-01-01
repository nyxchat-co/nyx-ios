import NyxDesignSystem
import Observation

/// The time and the loudness of the voice note being recorded, apart from `ChatUiState`: a sample
/// arrives twenty times a second, and only the strip that draws it reads this, so nothing else is
/// drawn again.
@MainActor
@Observable
final class VoiceMeter {
  struct Reading: Equatable {
    var elapsedMs: Int64 = 0
    /// How loud it has been, oldest first, 0 to `AttachmentUi.maxLevel`: `levelBars` at most.
    var levels: [Int] = []
  }

  /// The most bars the strip's waveform draws, as nyx-android's `VOICE_LEVEL_BARS`.
  static let levelBars = 128

  private(set) var reading = Reading()

  /// A sample of the recorder: `level` is its loudest value, 0 to 1.
  func add(elapsedMs: Int64, level: Float) {
    let bar = Int((level.squareRoot() * Float(AttachmentUi.maxLevel)).rounded(.towardZero))
    reading = Reading(
      elapsedMs: elapsedMs, levels: Array((reading.levels + [bar]).suffix(Self.levelBars)))
  }

  func clear() {
    reading = Reading()
  }
}
