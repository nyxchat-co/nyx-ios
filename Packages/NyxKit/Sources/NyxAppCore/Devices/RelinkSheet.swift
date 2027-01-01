import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI
import UIKit

/// Asks the person to unlink the devices that were linked before maximum. Only "Not now" keeps
/// them for good; a tap beside the sheet puts the question off.
struct RelinkSheet: View {
  @Environment(\.nyxTheme) private var theme

  let devices: [RelinkDevice]
  /// The sheet came on screen, or a system controller is over it.
  var onShown: () -> Void = {}
  let onUnlink: () -> Void
  let onKeep: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    BottomSheetModal(title: L10n.string(.maxAnonTitle), onDismiss: onDismiss) {
      VStack(alignment: .leading, spacing: NyxDimensions.textGap) {
        ForEach(Self.paragraphs(devices), id: \.self) { paragraph in
          Text(paragraph)
            .nyxTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(theme.colors.contentSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        VStack(spacing: NyxDimensions.buttonGap) {
          GlassButton(
            L10n.string(.mainReplacedUnlinkAction), size: .medium, fillsWidth: true, icon: nil,
            action: onUnlink)
          FlatButton(
            L10n.string(.lockScreenCallsNotNow), size: .medium, fillsWidth: true, action: onKeep)
        }
        .padding(.top, NyxDimensions.sectionGap - NyxDimensions.textGap)
      }
      .padding(.horizontal, NyxDimensions.spacingSmall)
    }
    .background { FrontWatch(onShown: onShown) }
    // The sheet comes unasked: a keyboard left up would cover it and type into what is behind it
    .onAppear {
      UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
  }

  static func paragraphs(_ devices: [RelinkDevice]) -> [String] {
    [
      L10n.string(.maxAnonymityRelinkDevices, devices.map(\.name).joined(separator: ", ")),
      L10n.string(.maxAnonymityRelinkKeep),
    ]
  }
}
