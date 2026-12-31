import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI
import UIKit

/// "Can't connect privately": waiting is the default, and a tap beside the sheet waits too. Only an
/// offer that `StandardOffer.canSwitch` says what Standard shows and has the button for it.
struct StandardOfferSheet: View {
  @Environment(\.nyxTheme) private var theme

  let offer: StandardOffer
  /// The sheet came on screen, or a system controller is over it.
  var onShown: () -> Void = {}
  let onKeepWaiting: () -> Void
  let onSwitch: () -> Void
  let onOpenSettings: () -> Void

  var body: some View {
    BottomSheetModal(title: L10n.string(.torOfferTitle), onDismiss: onKeepWaiting) {
      VStack(alignment: .leading, spacing: NyxDimensions.textGap) {
        ForEach(Self.paragraphs(offer), id: \.self) { key in
          Text(L10n.string(key))
            .nyxTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(theme.colors.contentSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        VStack(spacing: NyxDimensions.buttonGap) {
          GlassButton(
            L10n.string(.torOfferWait), size: .medium, fillsWidth: true, icon: nil,
            fitsOneLine: true, action: onKeepWaiting)
          if offer.canSwitch {
            FlatButton(
              L10n.string(.torOfferSwitch), size: .medium, fillsWidth: true, fitsOneLine: true,
              action: onSwitch)
          }
          FlatButton(
            L10n.string(Self.settingsKey(offer)), size: .medium, fillsWidth: true,
            fitsOneLine: true, action: onOpenSettings)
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

  static func paragraphs(_ offer: StandardOffer) -> [L10nKey] {
    var keys: [L10nKey] = [.torOfferBody]
    if offer.canSwitch { keys.append(.torOfferSwitchBody) }
    if offer.linked { keys.append(.torOfferMainDevice) }
    return keys
  }

  static func settingsKey(_ offer: StandardOffer) -> L10nKey {
    offer.level.maxAnonymity ? .torOfferPrivacySettings : .torBannerAction
  }
}

/// Says that the sheet came into a window, and goes on saying so while a controller the system
/// presents (a share sheet, a picker, an alert) is over that window: SwiftUI draws the sheet under
/// it all along and hears nothing when it is dismissed, so this looks as long as it is there.
private struct FrontWatch: UIViewRepresentable {
  static let interval = Duration.milliseconds(100)

  let onShown: () -> Void

  func makeUIView(context: Context) -> Probe { Probe() }

  func updateUIView(_ probe: Probe, context: Context) { probe.onShown = onShown }

  final class Probe: UIView {
    var onShown: () -> Void = {}
    private var watch: Task<Void, Never>?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      watch?.cancel()
      guard window != nil else { return }
      watch = Task { [weak self] in
        // It came into a window: the first time, or back from under a full screen
        self?.onShown()
        while (try? await Task.sleep(for: FrontWatch.interval)) != nil {
          guard let self else { return }
          if window?.rootViewController?.presentedViewController != nil { onShown() }
        }
      }
    }
  }
}

#Preview("StandardOfferSheet") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    StandardOfferSheet(
      offer: StandardOffer(level: .tor, linked: false), onKeepWaiting: {}, onSwitch: {},
      onOpenSettings: {})
  }
  .nyxTheme()
}
