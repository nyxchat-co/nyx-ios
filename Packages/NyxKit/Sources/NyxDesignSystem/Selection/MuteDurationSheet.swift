import NyxDomain
import NyxL10n
import SwiftUI

extension MuteDuration {
  var labelKey: L10nKey {
    switch self {
    case .hour: .muteFor1Hour
    case .eightHours: .muteFor8Hours
    case .day: .muteFor1Day
    case .week: .muteFor1Week
    case .always: .muteAlways
    }
  }
}

/// How long to mute a chat for: the five choices, each of which mutes at once.
public struct MuteDurationSheet: View {
  @Environment(\.nyxTheme) private var theme

  let onChoose: (MuteDuration) -> Void
  let onDismiss: () -> Void

  public init(onChoose: @escaping (MuteDuration) -> Void, onDismiss: @escaping () -> Void) {
    self.onChoose = onChoose
    self.onDismiss = onDismiss
  }

  public var body: some View {
    BottomSheetModal(title: L10n.string(.muteSheetTitle), onDismiss: onDismiss) {
      VStack(spacing: 0) {
        ForEach(MuteDuration.allCases, id: \.self) { duration in
          Button {
            onChoose(duration)
          } label: {
            Text(L10n.string(duration.labelKey))
              .nyxTextStyle(NyxTypography.titleMedium)
              .foregroundStyle(theme.colors.content)
              .padding(.horizontal, .ui(20))
              .frame(
                maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget, alignment: .leading
              )
              .contentShape(Rectangle())
          }
          .buttonStyle(NyxPressStyle())
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(L10n.string(.muteSheetTitle))
    }
  }
}

#Preview("MuteDurationSheet") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    MuteDurationSheet(onChoose: { _ in }, onDismiss: {})
  }
  .nyxTheme()
}
