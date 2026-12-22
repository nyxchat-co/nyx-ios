import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The first screen of onboarding: the logo, the language button, the pitch, the carousel and
/// "Set up", with a link to the terms under it; "Set up" and "Restore" mean the user accepts them.
///
/// Once "Set up" has picked where to go, the screen calls `onNavigate` with it, Android's
/// `navigationHandler.navigate(destination)`, and tells the view model it has. The language
/// button opens the language picker over the screen, which blurs behind it.
///
/// The restore part (`WelcomeRestoreViewModel`) adds "Restore or transfer from old phone" over
/// "Set up", the choice it opens, and the reason a restore failed, if one did. The choice ends in
/// the same `onNavigate`: the PIN setup, or the login of a device that is set up already.
///
/// The screen keeps the first view models it is given and starts them as it appears
/// (`WelcomeViewModel.onAppear()`, `WelcomeRestoreViewModel.onAppear()`); a view model built for a
/// later evaluation of the parent is dropped without having run anything.
public struct WelcomeScreen: View {
  @State private var viewModel: WelcomeViewModel
  @State private var restoreViewModel: WelcomeRestoreViewModel
  private let onNavigate: (WelcomeDestination) -> Void

  @Environment(\.inAppNotifier) private var notifier
  @State private var shownNotice: Notice?

  public init(
    viewModel: WelcomeViewModel, restoreViewModel: WelcomeRestoreViewModel,
    onNavigate: @escaping (WelcomeDestination) -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    _restoreViewModel = State(initialValue: restoreViewModel)
    self.onNavigate = onNavigate
  }

  /// Where "Set up" leads, once the view model has decided and until the screen has gone there.
  private var pendingDestination: WelcomeDestination? {
    viewModel.state.shouldNavigateToSetup ? viewModel.state.navigationDestination : nil
  }

  public var body: some View {
    WelcomeContent(
      state: viewModel.state,
      restoreState: restoreViewModel.state,
      onLanguageButtonClicked: viewModel.onLanguageButtonClicked,
      onSetupClicked: viewModel.onSetupClicked,
      onLanguageSelected: viewModel.onLanguageSelected,
      onLanguageModalDismissed: viewModel.onLanguageModalDismissed,
      onRestoreOrTransferClicked: restoreViewModel.onRestoreOrTransferClicked,
      onModeChosen: restoreViewModel.onModeChosen,
      onChoiceDismissed: restoreViewModel.onChoiceDismissed
    )
    .onboardingStepChrome()
    .onAppear {
      viewModel.onAppear()
      restoreViewModel.onAppear()
    }
    .task {
      // The restore choice ends in the PIN setup, or the login of a device that is set up already.
      for await destination in restoreViewModel.destinations.stream {
        onNavigate(destination)
      }
    }
    .onChange(of: restoreViewModel.notice, initial: true) { _, notice in show(notice) }
    .onDisappear { show(nil) }
    .onChange(of: pendingDestination, initial: true) { _, destination in
      guard let destination else { return }
      onNavigate(destination)
      viewModel.onNavigationHandled()
    }
  }

  /// Says why the last restore did not finish, or that this phone is erased, until it is put away.
  private func show(_ restoreNotice: RestoreNotice?) {
    if let shownNotice { notifier?.withdraw(shownNotice) }
    shownNotice = restoreNotice.map {
      Notice(
        tone: .error, title: L10n.string(BackupFailureText.key(for: $0)),
        onDismiss: restoreViewModel.onNoticeDismissed)
    }
    if let shownNotice { notifier?.show(shownNotice) }
  }
}

/// `WelcomeScreen` drawn from a state, so a preview can show any.
struct WelcomeContent: View {
  @Environment(\.nyxTheme) private var theme
  /// The gap between the logo and "Nyx", 12.5 points.
  static let logoSpacing: CGFloat = .ui(12.5)
  /// The logo's side, 50 points.
  static let logoSize: CGFloat = .ui(50)
  /// The space above the header, under the status bar.
  static let topSpacing: CGFloat = .ui(16)
  /// The padding at the sides, 40 points.
  static let horizontalPadding: CGFloat = .ui(40)
  /// The space between "Restore" and the terms link.
  static let termsLinkSpacing: CGFloat = .ui(4)
  /// The language code shown before the languages have loaded.
  static let defaultLanguageCode = "EN"

  static let appNameStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(35))
  static let languageCodeStyle = NyxTypography.ambient.merging(
    fontFamily: .systemDefault, fontWeight: .normal, fontSize: .ui(16))
  static let headingStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(48), lineHeight: .ui(56),
    letterSpacing: .ui(-2.4))
  static let subtitleStyle = NyxTypography.ambient.merging(
    fontFamily: .systemDefault, fontWeight: .normal, fontSize: .ui(16))
  /// "Restore or transfer from old phone": the default font at 16.
  /// The space between "Set up" and "Restore".
  static let bottomSpacing: CGFloat = .ui(20)

  let state: WelcomeUiState
  let restoreState: WelcomeRestoreUiState
  let onLanguageButtonClicked: () -> Void
  let onSetupClicked: () -> Void
  let onLanguageSelected: (String) -> Void
  let onLanguageModalDismissed: () -> Void
  let onRestoreOrTransferClicked: () -> Void
  let onModeChosen: (RestoreMode) -> Void
  let onChoiceDismissed: () -> Void

  /// The language button's text: the app language's code in capitals.
  var languageCode: String {
    state.currentLanguage?.code.uppercased() ?? Self.defaultLanguageCode
  }

  var body: some View {
    ZStack {
      ScrollingScreenColumn(alignment: .center) { page }
        .background(theme.colors.background.color.ignoresSafeArea())
        .bottomActionBar {
          VStack(spacing: Self.termsLinkSpacing) {
            VStack(alignment: .trailing, spacing: Self.bottomSpacing) {
              GlassButton(
                L10n.string(.welcomeSetUp), size: .large, fillsWidth: true,
                enabled: !state.isLoading, action: onSetupClicked)
              FlatButton(
                L10n.string(.welcomeRestore), size: .large, fillsWidth: true,
                action: onRestoreOrTransferClicked)
            }
            TermsLink()
          }
          .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .modalBlur(state.showLanguageModal || restoreState.showChoice)

      // Transfer from the old phone, or restore from a backup file
      InfoModal(
        isVisible: restoreState.showChoice,
        title: L10n.string(.welcomeRestoreChoiceTitle),
        message: L10n.string(.welcomeRestoreChoiceMessage),
        primaryButtonText: L10n.string(.welcomeRestoreChoiceTransfer),
        secondaryButtonText: L10n.string(.welcomeRestoreChoiceFile),
        tertiaryButtonText: L10n.string(.welcomeRestoreChoiceLinked),
        onPrimaryClick: { onModeChosen(.fromTransfer) },
        onSecondaryClick: { onModeChosen(.fromFile) },
        onTertiaryClick: { onModeChosen(.linkDevice) },
        onDismiss: onChoiceDismissed
      )

      if state.showLanguageModal {
        LanguageSelectionModal(
          languages: LanguageSelectionModal.options(state.availableLanguages),
          matches: { SearchText.matches($0, query: $1) },
          onLanguageSelected: onLanguageSelected,
          onDismiss: onLanguageModalDismissed
        )
      }
    }
  }

  /// The pitch over the actions: the pitch takes the room the actions leave, and the whole page
  /// scrolls when a short screen leaves too little.
  private var page: some View {
    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 0) {
        Spacer()
          .frame(height: Self.topSpacing)

        VStack(alignment: .leading, spacing: 0) {
          header

          Spacer()
            .frame(height: .ui(28))

          VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
            Text(L10n.string(.welcomeChatBetter))
              .nyxTextStyle(Self.headingStyle)
              .foregroundStyle(theme.colors.content)
            Text(L10n.string(.welcomeSubtitle))
              .nyxTextStyle(Self.subtitleStyle)
              .foregroundStyle(theme.colors.contentSecondary)
          }
          .frame(maxWidth: .infinity, alignment: .leading)

          Spacer()
            .frame(height: .ui(16))
          SecurityFeatureCarousel()
        }
        .padding(.horizontal, Self.horizontalPadding)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var header: some View {
    HStack(alignment: .center, spacing: 0) {
      HStack(alignment: .bottom, spacing: Self.logoSpacing) {
        // Decorative: the "Nyx" wordmark beside it already says the name.
        NyxLogo()
          .frame(width: Self.logoSize, height: Self.logoSize)
          .foregroundStyle(theme.colors.content)
        Text(L10n.string(.appName))
          .nyxTextStyle(Self.appNameStyle)
          .foregroundStyle(theme.colors.content)
      }

      Spacer(minLength: 0)

      Button(action: onLanguageButtonClicked) {
        HStack(spacing: .ui(4)) {
          Text(languageCode)
            .nyxTextStyle(Self.languageCodeStyle)
          // Decorative: the code beside it is the button's label.
          NyxIconView(icon: .chevronDown, size: .ui(20))
        }
        .foregroundStyle(theme.colors.contentSecondary)
        // A minimum height only: the header is already 50 points tall from the logo, so this costs
        // nothing, while a minimum width would move the content inside the row.
        .frame(minHeight: NyxDimensions.minTouchTarget)
      }
      .buttonStyle(NyxPressStyle())
      .accessibilityElement(children: .combine)
      .accessibilityHint(L10n.string(.contentDescChangeLanguage))
    }
  }
}

#Preview("WelcomeScreen") {
  WelcomeContent(
    state: WelcomeUiState(currentLanguage: Language(code: "en", displayName: "English")),
    restoreState: WelcomeRestoreUiState(),
    onLanguageButtonClicked: {},
    onSetupClicked: {},
    onLanguageSelected: { _ in },
    onLanguageModalDismissed: {},
    onRestoreOrTransferClicked: {},
    onModeChosen: { _ in },
    onChoiceDismissed: {}
  )
  .nyxTheme()
}

#Preview("WelcomeScreen, languages") {
  WelcomeContent(
    state: WelcomeUiState(
      showLanguageModal: true,
      availableLanguages: [
        Language(code: "en", displayName: "English", isSelected: true),
        Language(code: "es", displayName: "Español"),
        Language(code: "fr", displayName: "Français"),
        Language(code: "de", displayName: "Deutsch"),
      ],
      currentLanguage: Language(code: "en", displayName: "English", isSelected: true)
    ),
    restoreState: WelcomeRestoreUiState(),
    onLanguageButtonClicked: {},
    onSetupClicked: {},
    onLanguageSelected: { _ in },
    onLanguageModalDismissed: {},
    onRestoreOrTransferClicked: {},
    onModeChosen: { _ in },
    onChoiceDismissed: {}
  )
  .nyxTheme()
}

#Preview("WelcomeScreen, restore choice") {
  WelcomeContent(
    state: WelcomeUiState(currentLanguage: Language(code: "en", displayName: "English")),
    restoreState: WelcomeRestoreUiState(showChoice: true),
    onLanguageButtonClicked: {},
    onSetupClicked: {},
    onLanguageSelected: { _ in },
    onLanguageModalDismissed: {},
    onRestoreOrTransferClicked: {},
    onModeChosen: { _ in },
    onChoiceDismissed: {}
  )
  .nyxTheme()
}
