import NyxL10n
import SwiftUI

/// A second way out of `ErrorState`, beside Retry.
public struct ErrorStateAction {
  public let label: String
  public let onClick: () -> Void

  public init(label: String, onClick: @escaping () -> Void) {
    self.label = label
    self.onClick = onClick
  }
}

/// What a screen shows where its data should be when the data could not load: an icon, what
/// failed, one sentence of why, and a Retry (left out with a nil `onRetry`, for a failure retrying
/// cannot fix). Centred in the space it is given, which the screen has already inset, and
/// scrollable so a short landscape window never clips it.
public struct ErrorState: View {
  @Environment(\.nyxTheme) private var theme
  let title: String
  let message: String
  let onRetry: (() -> Void)?
  let secondaryAction: ErrorStateAction?

  public init(
    title: String,
    message: String,
    onRetry: (() -> Void)?,
    secondaryAction: ErrorStateAction? = nil
  ) {
    self.title = title
    self.message = message
    self.onRetry = onRetry
    self.secondaryAction = secondaryAction
  }

  public var body: some View {
    GeometryReader { proxy in
      ScrollView {
        content
          .frame(maxWidth: .infinity, minHeight: proxy.size.height)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
  }

  private var content: some View {
    VStack(spacing: 0) {
      NyxIconView(icon: .alertTriangle, size: NyxDimensions.iconSizeLarge)
        .foregroundStyle(theme.colorScheme.onBackground.copy(alpha: Self.textAlpha))
      Text(title)
        .nyxTextStyle(NyxTypography.titleLarge)
        .foregroundStyle(theme.colorScheme.onBackground)
        .multilineTextAlignment(.center)
        .padding(.top, NyxDimensions.spacingMedium)
        .accessibilityAddTraits(.isHeader)
      Text(message)
        .nyxTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(theme.colorScheme.onBackground.copy(alpha: Self.textAlpha))
        .multilineTextAlignment(.center)
        .padding(.top, NyxDimensions.spacingSmall)
      if let onRetry {
        GlassButton(L10n.string(.errorActionRetry), size: .small, icon: nil, action: onRetry)
          .padding(.top, NyxDimensions.spacingLarge)
      }
      if let secondaryAction {
        FlatButton(secondaryAction.label, size: .small, action: secondaryAction.onClick)
          .padding(.top, onRetry == nil ? NyxDimensions.spacingLarge : NyxDimensions.spacingSmall)
      }
    }
    .padding(NyxDimensions.paddingXLarge)
  }

  private static let textAlpha: Float = 0.7
}
