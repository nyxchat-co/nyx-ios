import SwiftUI

/// The buttons of a modal or sheet: the primary action as a full-width glass button, and under it
/// Cancel, Not now or whatever dismisses, as a full-width text-only button (`ModalCancelButton`).
/// A destructive primary passes its own `fill` and `onFill`. The stack draws no container.
public struct ModalButtons: View {
  let primary: String
  let icon: NyxIcon?
  let enabled: Bool
  let fill: NyxColor?
  let onFill: NyxColor?
  let primaryIdentifier: String?
  let onPrimary: () -> Void
  let cancel: String?
  let cancelEnabled: Bool
  let onCancel: () -> Void
  let tertiary: String?
  let onTertiary: () -> Void

  public init(
    primary: String,
    icon: NyxIcon? = nil,
    enabled: Bool = true,
    fill: NyxColor? = nil,
    onFill: NyxColor? = nil,
    primaryIdentifier: String? = nil,
    onPrimary: @escaping () -> Void,
    cancel: String? = nil,
    cancelEnabled: Bool = true,
    onCancel: @escaping () -> Void = {},
    tertiary: String? = nil,
    onTertiary: @escaping () -> Void = {}
  ) {
    self.primary = primary
    self.icon = icon
    self.enabled = enabled
    self.fill = fill
    self.onFill = onFill
    self.primaryIdentifier = primaryIdentifier
    self.onPrimary = onPrimary
    self.cancel = cancel
    self.cancelEnabled = cancelEnabled
    self.onCancel = onCancel
    self.tertiary = tertiary
    self.onTertiary = onTertiary
  }

  public var body: some View {
    VStack(spacing: .ui(12)) {
      GlassButton(
        primary, size: .medium, fillsWidth: true, enabled: enabled, icon: icon, fitsOneLine: true,
        fill: fill, onFill: onFill, action: onPrimary
      )
      .modifier(OptionalIdentifier(identifier: primaryIdentifier))
      if let cancel {
        ModalCancelButton(cancel, enabled: cancelEnabled, action: onCancel)
      }
      if let tertiary {
        ModalCancelButton(tertiary, enabled: cancelEnabled, action: onTertiary)
      }
    }
  }
}

private struct OptionalIdentifier: ViewModifier {
  let identifier: String?

  @ViewBuilder
  func body(content: Content) -> some View {
    if let identifier { content.accessibilityIdentifier(identifier) } else { content }
  }
}

/// Cancel, Not now or any other way out of a modal: Material's TextButton at full width, its text
/// in the secondary content colour.
public struct ModalCancelButton: View {
  @Environment(\.nyxTheme) private var theme
  let text: String
  let enabled: Bool
  let action: () -> Void

  public init(_ text: String, enabled: Bool = true, action: @escaping () -> Void) {
    self.text = text
    self.enabled = enabled
    self.action = action
  }

  public var body: some View {
    TextButton(fillsWidth: true, action: action) {
      Text(text)
        .nyxTextStyle(ComponentTextStyles.infoModalSecondary)
        .foregroundStyle(theme.colors.contentSecondary)
        .opacity(enabled ? 1 : 0.4)
    }
    .disabled(!enabled)
  }
}
