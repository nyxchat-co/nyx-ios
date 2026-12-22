import NyxCallProtocol
import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// A call in the thread (`docs/protocols/calls.md`, "On the device"): a centred pill, like the date
/// separator, with the kind of call, how it ended and, for an answered one, how long it talked.
struct CallRowView: View {
  let row: ChatRow.CallRow
  let time: String

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let plate = theme.colors.content.copy(alpha: 0.05).compositeOver(theme.colors.background)
    return HStack(spacing: NyxDimensions.spacingXSmall) {
      NyxIconView(icon: row.media.contains(.video) ? .video : .phone, size: .ui(14))
      Text(text)
        .nyxTextStyle(NyxTypography.bodySmall)
    }
    .foregroundStyle(
      theme.colorScheme.onSurface.copy(
        alpha: row.outcome == .missed ? 1 : MessageItemDefaults.metaAlpha)
    )
    .padding(.horizontal, NyxDimensions.spacingSmall + NyxDimensions.spacingXSmall)
    .padding(.vertical, NyxDimensions.spacingXSmall)
    .background(plate.color, in: Capsule())
    .frame(maxWidth: .infinity)
    .padding(.vertical, NyxDimensions.messageGroupSpacing)
    .accessibilityElement(children: .combine)
  }

  private var text: String {
    var parts = [
      L10n.string(row.media.contains(.video) ? .callVideoCall : .callVoiceCall), outcomeText,
    ]
    if let duration = row.durationMs, row.outcome == .answered {
      let seconds = duration / 1_000
      parts.append(String(format: "%d:%02d", seconds / 60, seconds % 60))
    }
    parts.append(time)
    return parts.joined(separator: " · ")
  }

  private var outcomeText: String {
    L10n.string(row.outcome.logKey(direction: row.direction))
  }
}
