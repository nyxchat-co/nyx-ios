import NyxDesignSystem
import NyxL10n
import SwiftUI

/// The way back from Standard above the chat list: one quiet line, the whole of it the button.
struct StandardReturnRow: View {
  var onDrawn: () -> Void = {}
  let onTap: () -> Void

  var body: some View {
    Button(action: onTap) {
      WhistleBanner(message: L10n.string(.torOfferReturnRow))
        .frame(minHeight: NyxDimensions.minTouchTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle())
    .onAppear(perform: onDrawn)
  }
}

#Preview("StandardReturnRow") {
  StandardReturnRow {}
    .nyxTheme()
}
