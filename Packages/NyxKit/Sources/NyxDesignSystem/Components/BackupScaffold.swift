import NyxL10n
import SwiftUI

/// The frame of every backup and transfer screen: nyx-android's `BackupScaffold`. The top bar of
/// the Settings sub-screens (back arrow, large title, quieter subtitle) over a scrolling column.
/// `onBack` nil hides the arrow, for the steps that cannot be left. With an arrow, a thin bar
/// holds only the arrow and the title scrolls away with the content, then returns small beside the
/// arrow (`ScrollTitleBar`); without one, the whole header scrolls. On a low screen the keyboard
/// leaves no room for a tall fixed header.
///
/// The Storage screens use it too, as nyx-android's do. It lives here, in the module every feature
/// shares, because no feature module sees a sibling.
///
/// The bar is hidden, so the screen draws its own; VoiceOver's
/// escape gesture is the arrow's action.
public struct BackupScaffold<Content: View>: View {
  let title: String
  let subtitle: String?
  let onBack: (() -> Void)?
  @ViewBuilder let content: () -> Content

  @Environment(\.nyxTheme) private var theme
  /// The safe area's insets, which the top spacing is measured against.
  @State private var safeAreaInsets = EdgeInsets()
  @State private var isTitleGone = false

  public init(
    title: String, subtitle: String? = nil, onBack: (() -> Void)? = nil,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.title = title
    self.subtitle = subtitle
    self.onBack = onBack
    self.content = content
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let onBack { bar(onBack: onBack) }

      ScrollViewReader { proxy in
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 0) {
            header
            VStack(alignment: .leading, spacing: NyxDimensions.spacingMedium) {
              content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
            .padding(.bottom, NyxDimensions.spacingXLarge)
          }
        }
        .scrollDismissesKeyboard(.interactively)
        // A header without a bar would otherwise pass behind the clock
        .overlay(alignment: .top) {
          Color.clear.frame(height: 0)
            .background(theme.colorScheme.background.color, ignoresSafeAreaEdges: .top)
        }
        .environment(
          \.backupScrollTo,
          { id in
            withAnimation { proxy.scrollTo(id, anchor: .center) }
          })
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(theme.colorScheme.background.color.ignoresSafeArea())
    .onGeometryChange(for: EdgeInsets.self, of: \.safeAreaInsets) { safeAreaInsets = $0 }
    // No navigation bar and no edge swipe: the screen leads back through its own arrow, or not at
    // all while its work runs.
    .navigationBarBackButtonHidden()
    .toolbar(.hidden, for: .navigationBar)
    .accessibilityAction(.escape) { onBack?() }
  }

  private func bar(onBack: @escaping () -> Void) -> some View {
    ScrollTitleBar(title: title, showsTitle: isTitleGone) {
      NyxIconButton(action: onBack) {
        NyxIconView(
          icon: .chevronLeft,
          size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.settingsContentDescBack)
        )
        .foregroundStyle(theme.colorScheme.onBackground)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    // Android places this bar at the top of the screen, under the status bar, so its 16 points
    // are measured from the screen's edge.
    .padding(
      .top,
      EdgeToEdge.spacing(
        fromScreenEdge: NyxDimensions.spacingMedium, safeAreaInset: safeAreaInsets.top)
    )
    .background(theme.colorScheme.background.color, ignoresSafeAreaEdges: .top)
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 0) {
      if onBack != nil {
        Spacer()
          .frame(height: NyxDimensions.spacingSmall)
      } else {
        Spacer()
          .frame(
            height: EdgeToEdge.spacing(
              fromScreenEdge: NyxDimensions.spacingMedium, safeAreaInset: safeAreaInsets.top)
              + NyxDimensions.spacingLarge)
      }

      Text(title)
        .nyxTextStyleInLineBox(NyxTypography.displayMedium)
        .foregroundStyle(theme.colorScheme.onBackground)
        .accessibilityAddTraits(.isHeader)
        .scrollsIntoTitleBar($isTitleGone)

      if let subtitle {
        Spacer()
          .frame(height: NyxDimensions.spacingSmall)

        Text(subtitle)
          .nyxTextStyleInLineBox(NyxTypography.titleSmall)
          .foregroundStyle(
            theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.secondaryAlpha))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .padding(.bottom, NyxDimensions.spacingMedium)
  }
}

private struct BackupScrollToKey: EnvironmentKey {
  static let defaultValue: @Sendable (AnyHashable) -> Void = { _ in }
}

extension EnvironmentValues {
  /// Scrolls the scaffold's column to the view with this `.id`, so a focused field stays above the
  /// keyboard.
  public var backupScrollTo: @Sendable (AnyHashable) -> Void {
    get { self[BackupScrollToKey.self] }
    set { self[BackupScrollToKey.self] = newValue }
  }
}
