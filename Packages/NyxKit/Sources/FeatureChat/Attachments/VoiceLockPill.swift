//
// Copyright 2025 Signal Messenger, LLC
// SPDX-License-Identifier: AGPL-3.0-only
//
// Ported from Signal-iOS (https://github.com/signalapp/Signal-iOS), `VoiceMemoLockView` in
// `ConversationInputToolbar+VoiceMemo.swift` and the lock handling of `ConversationInputToolbar`,
// with its `lock` and `chevron-up` symbols. Recoloured with the theme's surface colours.
//

import NyxDesignSystem
import SwiftUI

/// What the pill shows for the share of the lock slide done: its height, the chevron's opacity and
/// whether the padlock is closed. A pure function of the drag, so a table can pin it.
struct VoiceLockPillMotion: Equatable {
  let height: CGFloat
  let chevronAlpha: CGFloat
  let isClosed: Bool

  static let width: CGFloat = NyxDimensions.composerVoiceLockPillWidth
  /// The full pill, from its top down to the centre of the mic it runs behind.
  static let fullHeight: CGFloat = NyxDimensions.composerVoiceLockPillHeight
  static let glyphSize: CGFloat = .ui(16)
  /// The padlock sits where the pill's final circle centres it.
  static let glyphTop: CGFloat = (width - glyphSize) / 2
  static let chevronTop: CGFloat = .ui(2)
  static let chevronSize: CGFloat = .ui(10)
  /// The share of the slide by which the chevron is gone, so it never meets the padlock.
  static let chevronGoneAt: CGFloat = 0.5

  /// `progress` is the share of the lock slide done, 0 to 1. The height shortens linearly from the
  /// full pill to a circle (height equals width) and the chevron is gone by half of the slide.
  static func at(progress: Float, locked: Bool) -> VoiceLockPillMotion {
    let p = locked ? 1 : CGFloat(min(max(progress, 0), 1))
    return VoiceLockPillMotion(
      height: fullHeight - (fullHeight - width) * p,
      chevronAlpha: min(max(1 - p / chevronGoneAt, 0), 1),
      isClosed: locked
    )
  }
}

/// The target above the held mic: a neutral capsule holding a padlock with a chevron under it. Its
/// top stays fixed and its bottom end follows the finger up, so it shortens to a circle at the lock
/// distance. The padlock is open while the finger drags and crossfades to closed at the lock; the
/// pill holds that for a moment, then fades out. It runs down behind the mic to its centre, waits
/// 400 ms and fades in where it stands, decelerating.
struct VoiceLockPill: View {
  let progress: Float
  let locked: Bool

  @Environment(\.nyxTheme) private var theme
  @State private var arrived = false
  @State private var leaving = false

  static let arrivalDelay: Duration = .milliseconds(400)
  static let arrivalDuration = 0.2
  /// The padlock's crossfade from open to closed.
  static let closeDuration: Duration = .milliseconds(150)
  /// How long the closed padlock stays before the pill fades.
  static let holdDuration: Duration = .milliseconds(200)
  static let fadeDuration: Duration = .milliseconds(200)
  /// From the lock to the pill's fade starting.
  static let fadeDelay: Duration = closeDuration + holdDuration
  /// From the lock to the pill being gone, when the composer turns locked.
  static let lockDelay: Duration = fadeDelay + fadeDuration

  var body: some View {
    let motion = VoiceLockPillMotion.at(progress: progress, locked: locked)
    let visible = arrived && !leaving

    VStack(spacing: 0) {
      ZStack {
        NyxIconView(icon: .lockOpen, size: VoiceLockPillMotion.glyphSize)
          .opacity(motion.isClosed ? 0 : 1)
        Image("VoiceLock", bundle: .module)
          .resizable()
          .scaledToFit()
          .opacity(motion.isClosed ? 1 : 0)
      }
      .frame(width: VoiceLockPillMotion.glyphSize, height: VoiceLockPillMotion.glyphSize)
      .animation(.easeInOut(duration: 0.15), value: motion.isClosed)
      .padding(.top, VoiceLockPillMotion.glyphTop)
      Image("VoiceChevronUp", bundle: .module)
        .resizable()
        .scaledToFit()
        .frame(width: VoiceLockPillMotion.chevronSize, height: VoiceLockPillMotion.chevronSize)
        .opacity(motion.chevronAlpha)
        .padding(.top, VoiceLockPillMotion.chevronTop)
    }
    .foregroundStyle(theme.colors.onContent)
    .frame(width: VoiceLockPillMotion.width, height: motion.height, alignment: .top)
    .background(theme.colors.content, in: Capsule())
    .clipShape(Capsule())
    .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
    // Its own full-height frame: nothing around the mic's small box caps the pill's height
    .frame(height: VoiceLockPillMotion.fullHeight, alignment: .top)
    .opacity(visible ? 1 : 0)
    .animation(
      leaving
        ? .easeInOut(duration: 0.2)
        : .timingCurve(0.33, 0.66, 0.66, 1, duration: Self.arrivalDuration),
      value: visible
    )
    // The top stays a full pill above the mic's centre, the bottom end follows the drag up from it
    .offset(y: -VoiceLockPillMotion.fullHeight / 2)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .task {
      try? await Task.sleep(for: Self.arrivalDelay)
      arrived = true
    }
    .task(id: locked) {
      guard locked else { return }
      try? await Task.sleep(for: Self.fadeDelay)
      leaving = true
    }
  }
}

#Preview("VoiceLockPill") {
  HStack(spacing: .ui(40)) {
    VoiceLockPill(progress: 0, locked: false)
    VoiceLockPill(progress: 0.5, locked: false)
    VoiceLockPill(progress: 1, locked: false)
  }
  .padding(.top, .ui(160))
  .padding()
  .background(NyxPalette.dark.background.color)
  .nyxTheme()
}
