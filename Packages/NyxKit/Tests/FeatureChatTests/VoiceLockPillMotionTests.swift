import NyxDesignSystem
import SwiftUI
import Testing

@testable import FeatureChat

/// `VoiceLockPillMotion`: the pill's height, chevron and padlock for each point of the lock slide.
struct VoiceLockPillMotionTests {
  struct Row: Sendable, CustomTestStringConvertible {
    let progress: Float
    let locked: Bool
    let height: CGFloat
    let chevron: CGFloat
    let closed: Bool
    var testDescription: String { "progress \(progress), locked \(locked)" }
  }

  static let rows: [Row] = [
    Row(progress: -1, locked: false, height: 110, chevron: 1, closed: false),
    Row(progress: 0, locked: false, height: 110, chevron: 1, closed: false),
    Row(progress: 0.125, locked: false, height: 100, chevron: 0.75, closed: false),
    Row(progress: 0.25, locked: false, height: 90, chevron: 0.5, closed: false),
    Row(progress: 0.5, locked: false, height: 70, chevron: 0, closed: false),
    Row(progress: 1, locked: false, height: 30, chevron: 0, closed: false),
    Row(progress: 2, locked: false, height: 30, chevron: 0, closed: false),
    Row(progress: 0.3, locked: true, height: 30, chevron: 0, closed: true),
  ]

  @Test("the pill shortens to a circle, the padlock closes at the lock", arguments: rows)
  func motion(row: Row) {
    let motion = VoiceLockPillMotion.at(progress: row.progress, locked: row.locked)
    #expect(abs(motion.height - .ui(row.height)) < 0.001)
    #expect(abs(motion.chevronAlpha - row.chevron) < 0.001)
    #expect(motion.isClosed == row.closed)
  }

  @Test("the padlock is centred where the final circle puts it, the chevron just under it")
  func glyphs() {
    #expect(VoiceLockPillMotion.glyphSize == .ui(16))
    #expect(abs(VoiceLockPillMotion.glyphTop - .ui(7)) < 0.001)
    #expect(VoiceLockPillMotion.chevronTop == .ui(2))
    #expect(VoiceLockPillMotion.chevronSize == .ui(10))
  }

  @Test("the lock waits for the closed padlock, its hold and the fade: 550 ms in all")
  func lockDelay() {
    #expect(VoiceLockPill.fadeDelay == .milliseconds(350))
    #expect(VoiceLockPill.lockDelay == .milliseconds(550))
  }
}
