import NyxL10n
import SwiftUI

/// A bottom sheet over a dimmed screen: `title`, when it is not empty,
/// over `content`, on a translucent panel. A tap on the dimmed screen, or VoiceOver's escape
/// gesture, calls `onDismiss`.
///
/// The title stays and `content` scrolls under it when the screen is too short for the sheet. A
/// `content` that scrolls by itself passes `scrolls: false` and keeps that scroll.
///
/// It draws over the whole screen, so a screen places it above its content. Android blurs the
/// screen behind the sheet when the caller passes a `HazeState`; this view draws no blur, so a
/// screen that wants one blurs its own content.
///
/// `bottom` holds the sheet's buttons. They float over the content with no container behind them:
/// the content scrolls under them, ends in space as tall as they are, and `liftedID`, a field of
/// the content, is scrolled clear of them once the keyboard is up.
public struct BottomSheetModal<Content: View, Bottom: View>: View {
  @Environment(\.nyxTheme) private var theme

  let title: String
  let onDismiss: () -> Void
  let scrolls: Bool
  let liftedID: AnyHashable?
  let content: Content
  let bottom: Bottom?

  public init(
    title: String,
    onDismiss: @escaping () -> Void,
    scrolls: Bool = true,
    liftedID: AnyHashable? = nil,
    @ViewBuilder content: () -> Content,
    @ViewBuilder bottom: () -> Bottom
  ) {
    self.title = title
    self.onDismiss = onDismiss
    self.scrolls = scrolls
    self.liftedID = liftedID
    self.content = content()
    self.bottom = bottom()
  }

  public var body: some View {
    BottomDialog(
      scrimColor: theme.colors.scrim,
      sheetColor: theme.colors.sheetGlass,
      onScrimTap: onDismiss,
      onEscape: onDismiss,
      scrolls: false
    ) {
      VStack(alignment: .leading, spacing: 0) {
        if !title.isEmpty {
          Text(title)
            .nyxTextStyle(ComponentTextStyles.sheetTitle)
            .foregroundStyle(theme.colors.content)
            .padding(.horizontal, .ui(8))
            .padding(.top, .ui(10))
            .padding(.bottom, NyxDimensions.textGap)
            .accessibilityAddTraits(.isHeader)
        }
        if let bottom {
          FloatingBottomScroll(liftedID: liftedID) {
            content
          } bottom: {
            bottom
          }
        } else if scrolls {
          ShrinkingScroll { content.frame(maxWidth: .infinity, alignment: .leading) }
        } else {
          content
        }
        Spacer()
          .frame(height: .ui(12))
      }
      .padding(.ui(12))
    }
  }
}

extension BottomSheetModal where Bottom == Never {
  /// A sheet with no buttons of its own.
  public init(
    title: String,
    onDismiss: @escaping () -> Void,
    scrolls: Bool = true,
    @ViewBuilder content: () -> Content
  ) {
    self.title = title
    self.onDismiss = onDismiss
    self.scrolls = scrolls
    self.liftedID = nil
    self.content = content()
    self.bottom = nil
  }
}

#Preview("BottomSheetModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    BottomSheetModal(title: L10n.string(.settingsLanguageLabel), onDismiss: {}) {
      ChatMenuItem(label: L10n.string(.chatMenuActionDelete), icon: .trash) {}
    }
  }
  .nyxTheme()
}
