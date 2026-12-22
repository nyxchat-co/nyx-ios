import NyxDesignSystem
import NyxDomain
import NyxFoundation
import SwiftUI

/// The line under a note that has a reminder: a bell, when it fires and, when it repeats, the glyph
/// of a repeat.
struct ReminderLine: View {
  let reminder: NoteReminder
  @Environment(\.nyxTheme) private var theme

  var body: some View {
    if let text = ReminderText.line(for: reminder, now: SystemClock().currentTimeMillis) {
      HStack(spacing: NyxDimensions.messageRowSpacing) {
        NyxIconView(icon: .bell, size: NyxDimensions.statusIconSize)
        Text(text)
          .nyxTextStyle(NyxTypography.bodySmall)
        if reminder.repeats != .none {
          NyxIconView(icon: .refresh, size: NyxDimensions.statusIconSize)
        }
      }
      .foregroundStyle(theme.colors.contentSecondary)
      .padding(.horizontal, NyxDimensions.spacingXSmall)
      .padding(.top, NyxDimensions.messageRowSpacing)
    }
  }
}
