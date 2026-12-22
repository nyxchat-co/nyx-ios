import NyxL10n
import SwiftUI

/// Where a whistle, a group we no longer take part in, or a connection the other person has not
/// accepted stands, as its row's chip says it. An active whistle, group or connection has no chip.
public enum StatusChipKind: CaseIterable, Sendable {
  /// A whistle the organisation has not accepted yet (`PENDING`).
  case whistlePending
  /// A closed whistle (`CLOSED`).
  case whistleClosed
  /// A group we left (`CLOSED`, `group_status_left`).
  case groupLeft
  /// A group whose creator removed us (`CLOSED`, `group_status_removed`,
  /// `docs/protocols/groups.md`, "Leaving and removal").
  case groupRemoved
  /// A connection we asked for and the other person has not accepted, within the invitation's
  /// lifetime (`PENDING`, `connection_status_waiting`).
  case connectionWaiting
  /// A connection whose invitation outlived its lifetime without an accept (`PENDING`,
  /// `connection_status_expired`).
  case connectionExpired

  /// The key of the chip's text.
  public var labelKey: L10nKey {
    switch self {
    case .whistlePending: return .whistlesStatusPending
    case .whistleClosed: return .whistlesStatusClosed
    case .groupLeft: return .groupStatusLeft
    case .groupRemoved: return .groupStatusRemoved
    case .connectionWaiting: return .connectionStatusWaiting
    case .connectionExpired: return .connectionStatusExpired
    }
  }
}

/// A small pill on a whistle's or a group's list row that says where it stands
/// (`WhistleStatusChip.kt`): its text in `bodySmall`, on `content` at 0.18, up to two lines.
///
/// It takes no taps and VoiceOver reads its text as part of the row.
public struct WhistleStatusChip: View {
  /// `WhistleDefaults.STATUS_CHIP_ALPHA`.
  static let backgroundAlpha = WhistleDefaults.statusChipAlpha
  /// `WhistleDefaults.SECONDARY_ALPHA`.
  static let textAlpha = WhistleDefaults.secondaryAlpha
  /// `STATUS_MAX_LINES`: "Waiting for the organisation" does not fit one line on a narrow row at a
  /// large text size, and cutting it loses who is waited on.
  static let maxLines = 2

  let kind: StatusChipKind
  @Environment(\.nyxTheme) private var theme

  public init(_ kind: StatusChipKind) {
    self.kind = kind
  }

  public var body: some View {
    Text(L10n.string(kind.labelKey))
      .nyxTextStyle(ComponentTextStyles.statusChip)
      .foregroundStyle(theme.colorScheme.onSurface.copy(alpha: Self.textAlpha))
      .lineLimit(Self.maxLines)
      .padding(.horizontal, NyxDimensions.statusChipHorizontalPadding)
      .padding(.vertical, NyxDimensions.statusChipVerticalPadding)
      // RoundedCornerShape(percent = 50)
      .background(
        theme.colors.content.copy(alpha: Self.backgroundAlpha),
        in: Capsule()
      )
  }
}

#Preview("WhistleStatusChip") {
  VStack(alignment: .leading, spacing: NyxDimensions.spacingSmall) {
    ForEach(StatusChipKind.allCases, id: \.self) { kind in
      WhistleStatusChip(kind)
    }
  }
  .padding(NyxDimensions.contentPaddingHorizontal)
  .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
