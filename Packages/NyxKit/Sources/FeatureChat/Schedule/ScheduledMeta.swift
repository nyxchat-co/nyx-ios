import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import SwiftUI

/// What a scheduled bubble says in place of its time: a clock and "Sends today at 17:00". Once the
/// time has passed and the message still waits, the app was locked or closed at the time, and it
/// says "Will send when you unlock" instead: the send happens when the app next runs. nyx-android's
/// `ScheduledMeta`.
///
/// The clock is not a status glyph: it says when, not whether the message has arrived.
struct ScheduledMeta: View {
  /// The time the message is scheduled for, epoch millis.
  let at: Int64
  let tint: NyxColor

  @State private var now = SystemClock().currentTimeMillis

  var body: some View {
    HStack(spacing: NyxDimensions.messageRowSpacing) {
      NyxIconView(icon: .clock, size: NyxDimensions.statusIconSize)
      Text(
        at <= now
          ? L10n.string(.scheduleSendsWhenUnlocked) : ScheduledMoment.of(at, now: now).sendsAtText
      )
      .nyxTextStyle(NyxTypography.bodySmall)
    }
    .foregroundStyle(tint)
    // The words change when the time comes, with the row still on screen
    .task(id: at) {
      let wait = at - SystemClock().currentTimeMillis
      if wait > 0 { try? await Task.sleep(for: .milliseconds(wait)) }
      if !Task.isCancelled { now = SystemClock().currentTimeMillis }
    }
  }
}
