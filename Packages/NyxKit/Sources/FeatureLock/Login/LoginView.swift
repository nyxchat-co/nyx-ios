import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The login screen: the greeting and either the PIN pad or, with biometric unlock on, the
/// fingerprint button. A pad that offers biometric unlock has a Face ID or Touch ID key.
///
/// Once the session is open (`LogInUiState.loginSuccess`) the screen calls `onLoginSuccess`,
/// Android's `navigateAndClearStack(HOME)`. The fingerprint button opens the system's biometric
/// prompt, which the view model raises through `BiometricVault`. The warning and
/// lockout modals show over the blurred screen; "I understand" closes either. An iOS app cannot
/// quit itself, so the lockout modal's button leaves the screen in its lockout state, where
/// Android ends the process (`exitProcess(0)`): see `LoginModal` and `docs/parity.md`.
///
/// The screen keeps the first view model it is given and starts it as it appears
/// (`LogInViewModel.onScreenAppeared()`, which runs `start()` and then `loadUserData()`, Android's
/// `LaunchedEffect`). It navigates on a `loginSuccess` that turns true while it shows, and consumes
/// it then (`LoginSuccessHandoff`); one left from an earlier login is dropped as it appears, so a
/// reused view model never skips the PIN.
public struct LoginView: View {
  @Environment(\.scenePhase) private var scenePhase
  @State private var viewModel: LogInViewModel
  private let onUpdate: (() -> Void)?
  private let onLoginSuccess: () -> Void

  /// - Parameter onUpdate: opens the App Store page of the app, nil while it has none.
  public init(
    viewModel: LogInViewModel,
    onUpdate: (() -> Void)? = nil,
    onLoginSuccess: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onUpdate = onUpdate
    self.onLoginSuccess = onLoginSuccess
  }

  public var body: some View {
    LoginContent(
      state: viewModel.state,
      onPinChange: viewModel.onPinChange,
      onPinResetHandled: viewModel.onPinResetHandled,
      onSwitchToPin: viewModel.switchToPin,
      onFingerprintClicked: viewModel.requestBiometricAuthentication,
      onWrongPinModalDismissed: viewModel.onWrongPinModalDismissed,
      onUpdate: onUpdate,
      onChatsUnreadableDismissed: viewModel.onChatsUnreadableDismissed,
      onChatsDamagedDismissed: viewModel.onChatsDamagedDismissed
    )
    // Android has no app bar here, and nothing to go back to: the login screen replaces the
    // stack.
    .navigationBarBackButtonHidden()
    .toolbar(.hidden, for: .navigationBar)
    .onAppear {
      viewModel.onScreenAppeared()
    }
    // The pad of a call keeps its view model for the next call
    .onDisappear {
      viewModel.forgetTypedPin()
    }
    // The call screen can show this on a locked phone, where the attempts cannot be read yet
    .onChange(of: scenePhase) { _, phase in
      if phase == .active {
        viewModel.onAppReturned()
        viewModel.start()
      }
      // Not `.inactive`, which the system's own biometric prompt brings
      if phase == .background { viewModel.onAppLeft() }
    }
    // Not at the first render: a loginSuccess there is one left from an earlier login.
    .onChange(of: viewModel.state.loginSuccess) { _, loginSuccess in
      LoginSuccessHandoff.handle(
        loginSuccess: loginSuccess, viewModel: viewModel, onLoginSuccess: onLoginSuccess)
    }
  }
}

/// The login screen's hand-off to the chat list: Android's `LaunchedEffect(uiState.loginSuccess)`,
/// acted on once.
enum LoginSuccessHandoff {
  /// `loginSuccess` changed: when it turned true the event is consumed
  /// (`LogInViewModel.onLoginSuccessHandled()`), so a later appearance of a reused view model
  /// cannot navigate on it, and `onLoginSuccess` navigates.
  @MainActor
  static func handle(
    loginSuccess: Bool, viewModel: LogInViewModel, onLoginSuccess: () -> Void
  ) {
    guard loginSuccess else { return }
    viewModel.onLoginSuccessHandled()
    onLoginSuccess()
  }
}

/// The warning and lockout modal of the login screen, decided from the state: Android's
/// `InfoModal` call in `LogInScreen`.
///
/// While locked out it says the account is locked and how long for, and only its button closes it
/// (no tap outside, no escape gesture). Android's button ends the process; an iOS app cannot quit
/// itself, so here it closes the modal and leaves the lockout state the screen shows under it
/// (`LoginPinEntry`: the lockout line counting down, no PIN pad, no fingerprint button) until the
/// lockout ends. Otherwise it warns of the last attempt, and the button and a tap outside close it.
/// The modal is raised by the attempt that starts a lockout, never by opening the screen on one.
struct LoginModal: Hashable {
  let isVisible: Bool
  let titleKey: L10nKey
  let messageKey: L10nKey
  /// The argument of `messageKey`: the lockout's time left, or nil.
  let messageArgument: String?
  let isDismissible: Bool
  /// Whether the PIN pad and the dots show under the greeting.
  let showsPinPad: Bool

  init(_ state: LogInUiState) {
    isVisible = state.showWrongPinModal
    if state.isLockedOut {
      titleKey = .loginAccountLocked
      messageKey = .modalAccountLockedMessage
      messageArgument = state.lockoutTimeOnly
    } else {
      titleKey = .securityWarningTitle
      messageKey = .modalWarningLastAttempt
      messageArgument = nil
    }
    isDismissible = !state.isLockedOut
    showsPinPad = !state.isLockedOut
  }

  var title: String { L10n.string(titleKey) }

  var message: String {
    messageArgument.map { L10n.string(messageKey, $0) } ?? L10n.string(messageKey)
  }
}

/// The greeting above the PIN pad and the fingerprint button.
enum LoginGreeting {
  /// The greeting for `hour` of the day, 0 to 23: morning from 5 to 11, afternoon from 12 to 16,
  /// evening otherwise.
  static func key(forHour hour: Int) -> L10nKey {
    switch hour {
    case 5...11: .greetingGoodMorning
    case 12...16: .greetingGoodAfternoon
    default: .greetingGoodEvening
    }
  }

  /// The greeting for `hour`, with no name: the screen is drawn before the PIN opens the vault, so
  /// it shows nothing of the profile.
  static func text(hour: Int) -> String {
    L10n.string(key(forHour: hour))
  }

  /// The hour of `date` in the device's calendar and time zone, as Android's `Calendar` reads it.
  static func hour(of date: Date = Date()) -> Int {
    Calendar.current.component(.hour, from: date)
  }
}

/// `LoginView` drawn from a state, so a preview can show any.
struct LoginContent: View {
  @Environment(\.nyxTheme) private var theme
  /// The space Android leaves above the greeting, 53 points from the top of the screen: Android
  /// draws edge to edge, so its "status bar space" includes the status bar.
  static let topSpacing: CGFloat = .ui(53)
  /// The padding at the sides, 40 points; the fingerprint layout pads its top and bottom by as
  /// much too.
  static let padding: CGFloat = .ui(40)
  /// The space under the fingerprint button, 93 points, inside the 40-point padding.
  static let fingerprintBottomSpacing: CGFloat = .ui(93)
  /// The side of the logo and of the fingerprint button, 80 points.
  static let logoSize: CGFloat = .ui(80)
  static let fingerprintButtonSize: CGFloat = .ui(80)
  /// The side the fingerprint drawable is fitted into, 64 points.
  static let fingerprintIconSize: CGFloat = .ui(64)

  static let greetingStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(36), lineHeight: .ui(40),
    letterSpacing: .ui(-1.8))
  static let instructionStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(16))
  static let fingerprintInstructionStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(16), lineHeight: .ui(20))

  /// `instruction` with a no-break space inside each biometry name, so no line splits one.
  static func keepingBiometryNamesWhole(_ instruction: String) -> String {
    DeviceBiometry.allCases.reduce(instruction) { text, biometry in
      text.replacingOccurrences(
        of: biometry.name, with: biometry.name.replacingOccurrences(of: " ", with: "\u{00A0}"))
    }
  }

  let state: LogInUiState
  let onPinChange: (String) -> Void
  let onPinResetHandled: () -> Void
  let onSwitchToPin: () -> Void
  let onFingerprintClicked: () -> Void
  let onWrongPinModalDismissed: () -> Void
  var onUpdate: (() -> Void)?
  var onChatsUnreadableDismissed: () -> Void = {}
  var onChatsDamagedDismissed: () -> Void = {}

  var body: some View {
    if state.isLoading {
      ProgressView()
        .progressViewStyle(.circular)
        .tint(theme.colors.content.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.colors.background.color.ignoresSafeArea())
    } else {
      ZStack {
        Group {
          // A lockout shows the PIN layout's lockout line whichever way the user unlocks: the
          // fingerprint button stays away until the lockout ends.
          if state.showPinInput || state.isLockedOut {
            LoginPinEntry(
              errorMessage: state.errorMessage,
              isLockedOut: !LoginModal(state).showsPinPad,
              lockoutMessage: state.lockoutMessage,
              shouldResetPin: state.shouldResetPin,
              onPinChange: onPinChange,
              onPinResetHandled: onPinResetHandled,
              biometry: state.offeredBiometry,
              onBiometryPressed: onFingerprintClicked
            )
          } else {
            LoginFingerprint(
              onSwitchToPin: onSwitchToPin,
              onFingerprintClicked: onFingerprintClicked
            )
          }
        }
        .modalBlur(state.showWrongPinModal || state.chatsUnreadable || state.chatsDamaged)

        let modal = LoginModal(state)
        InfoModal(
          isVisible: modal.isVisible,
          title: modal.title,
          message: modal.message,
          primaryButtonText: L10n.string(.modalIUnderstand),
          onPrimaryClick: onWrongPinModalDismissed,
          onDismiss: onWrongPinModalDismissed,
          isDismissible: modal.isDismissible
        )
        InfoModal(
          isVisible: state.chatsUnreadable,
          title: L10n.string(.updateRequiredTitle),
          message: L10n.string(.chatsUnreadable),
          primaryButtonText: onUpdate == nil ? nil : L10n.string(.updateRequiredAction),
          onPrimaryClick: { onUpdate?() },
          onDismiss: onChatsUnreadableDismissed
        )
        InfoModal(
          isVisible: state.chatsDamaged,
          title: L10n.string(.chatsDamagedTitle),
          message: L10n.string(.chatsDamaged),
          primaryButtonText: L10n.string(.modalIUnderstand),
          onPrimaryClick: onChatsDamagedDismissed,
          onDismiss: onChatsDamagedDismissed
        )
      }
    }
  }
}

/// The PIN layout: the greeting, the instruction or the lockout line, the dots and the pad.
/// Android's `PinInputSection`, which keeps the digits itself and hands each entry on. The pad is
/// the `PinEntryBody` of every PIN screen; while locked out only the greeting and the lockout line
/// show.
struct LoginPinEntry: View {
  @Environment(\.nyxTheme) private var theme
  let errorMessage: String
  let isLockedOut: Bool
  let lockoutMessage: String
  let shouldResetPin: Bool
  let onPinChange: (String) -> Void
  let onPinResetHandled: () -> Void
  /// The sensor of the pad's biometric key; nil for a pad without one.
  var biometry: DeviceBiometry?
  var onBiometryPressed: () -> Void = {}
  /// Told the keypad's frame in the global space, for the layout tests.
  var onKeypadFrame: ((CGRect) -> Void)?

  @State private var currentPin = ""

  var body: some View {
    let title = LoginGreeting.text(hour: LoginGreeting.hour())
    let subtitle = isLockedOut ? lockoutMessage : L10n.string(.loginEnterPasscodeInstruction)
    Group {
      if isLockedOut {
        ScrollView {
          PinHeader(title: title, subtitle: subtitle)
            .padding(.horizontal, NyxDimensions.pinScreenGutter)
        }
        .scrollBounceBehavior(.basedOnSize)
      } else {
        pad(title: title, subtitle: subtitle)
      }
    }
    .background(theme.colors.background.color.ignoresSafeArea())
    .onChange(of: shouldResetPin, initial: true) { _, shouldResetPin in
      if shouldResetPin {
        currentPin = ""
        onPinResetHandled()
      }
    }
  }

  private func pad(title: String, subtitle: String) -> some View {
    var entry = PinEntryBody(
      title: title, subtitle: subtitle, enteredPin: currentPin,
      isError: !errorMessage.isEmpty,
      onDigitPressed: { digit in
        if currentPin.utf16.count < PinPolicy.length {
          currentPin += digit
          onPinChange(currentPin)
        }
      },
      onBackspacePressed: {
        if !currentPin.isEmpty {
          currentPin = String(decoding: currentPin.utf16.dropLast(), as: UTF16.self)
          onPinChange(currentPin)
        }
      },
      errorMessage: errorMessage,
      biometryKey: biometry.map { biometry in
        PinBiometryKey(
          icon: biometry == .faceID ? .faceId : .fingerprint, label: biometry.name,
          action: onBiometryPressed)
      }
    )
    entry.onKeypadFrame = onKeypadFrame
    return entry
  }
}

/// The fingerprint layout: the logo over the mist, the greeting, "Use PIN instead" and the
/// fingerprint button.
struct LoginFingerprint: View {
  @Environment(\.nyxTheme) private var theme
  let onSwitchToPin: () -> Void
  let onFingerprintClicked: () -> Void

  /// The safe area's insets, which the screen-edge spacings are measured against.
  @State private var safeAreaInsets = EdgeInsets()

  var body: some View {
    ZStack {
      theme.colors.background.color.ignoresSafeArea()

      // Centred on the whole screen, as Android centres it in its edge-to-edge box.
      BlueMist()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()

      ScrollingScreenColumn(alignment: .center) {
        VStack(spacing: 0) {
          // The 40-point padding and the 53-point status bar space, from the top of the screen.
          Spacer()
            .frame(
              height: EdgeToEdge.spacing(
                fromScreenEdge: LoginContent.padding + LoginContent.topSpacing,
                safeAreaInset: safeAreaInsets.top))

          NyxLogo()
            .foregroundStyle(theme.colors.content)
            .frame(width: LoginContent.logoSize, height: LoginContent.logoSize)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.string(.contentDescNyxLogo))
            .accessibilityAddTraits(.isImage)

          Spacer()
            .frame(height: .ui(40))

          Text(LoginGreeting.text(hour: LoginGreeting.hour()))
            .nyxTextStyle(LoginContent.greetingStyle)
            .foregroundStyle(theme.colors.content)
            .multilineTextAlignment(.center)

          VStack(spacing: .ui(20)) {
            Spacer()
              .frame(height: .ui(20))

            BalancedText(
              LoginContent.keepingBiometryNamesWhole(
                DeviceBiometry.currentText(
                  named: .loginTouchBiometricInstructionDevice,
                  generic: .loginTouchFingerprintInstruction)),
              style: LoginContent.fingerprintInstructionStyle
            )
            .foregroundStyle(theme.colors.contentSecondary)
            .multilineTextAlignment(.center)

            // The touch target reaches down to the 48-point minimum, under the text, which keeps its
            // place at the top.
            Button(action: onSwitchToPin) {
              Text(L10n.string(.loginUsePinInstead))
                .nyxTextStyle(LoginContent.instructionStyle)
                .foregroundStyle(theme.colors.content)
                .frame(minHeight: NyxDimensions.minTouchTarget, alignment: .top)
            }
            .buttonStyle(NyxPressStyle())
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

          NyxIconButton(size: LoginContent.fingerprintButtonSize, action: onFingerprintClicked) {
            FingerprintIcon()
              .frame(
                width: LoginContent.fingerprintIconSize, height: LoginContent.fingerprintIconSize
              )
              .opacity(0.8)
              .accessibilityHidden(true)
          }
          .accessibilityLabel(L10n.string(.contentDescFingerprintButton))

          // The 93-point space and the 40-point padding, from the bottom of the screen.
          Spacer()
            .frame(
              height: EdgeToEdge.spacing(
                fromScreenEdge: LoginContent.fingerprintBottomSpacing + LoginContent.padding,
                safeAreaInset: safeAreaInsets.bottom))
        }
        .padding(.horizontal, LoginContent.padding)
        .frame(maxHeight: .infinity)
      }
      .onGeometryChange(for: EdgeInsets.self, of: \.safeAreaInsets) { safeAreaInsets = $0 }
    }
  }
}

/// The drawable `fingerprint` (`res/drawable/fingerprint.xml`): twenty arcs in a 49 by 68
/// viewport, each white at 0.5, fitted into the frame. Android tints it white at 0.8, which keeps
/// each pixel's alpha and scales it by 0.8; the caller sets that opacity.
struct FingerprintIcon: View {
  @Environment(\.nyxTheme) private var theme
  /// The drawable's viewport.
  static let viewport = CGSize(width: 49, height: 68)
  /// The `android:fillAlpha` of every path.
  static let fillAlpha: Float = 0.5

  /// The `android:pathData` of the drawable's paths, in order.
  static let pathData = [
    "M36.028,59.98C40.436,55.112 44.114,49.63 46.948,43.706"
      + "C47.006,43.58 47.089,43.467 47.191,43.374C47.293,43.28 47.413,43.208 47.543,43.161"
      + "C47.674,43.114 47.812,43.093 47.95,43.1C48.089,43.107 48.224,43.141 48.349,43.201"
      + "C48.475,43.261 48.586,43.345 48.679,43.448C48.771,43.551 48.842,43.672 48.888,43.802"
      + "C48.934,43.933 48.953,44.072 48.944,44.21C48.936,44.348 48.9,44.484 48.839,44.608"
      + "C45.919,50.716 42.127,56.367 37.583,61.385C36.293,62.813 34.932,64.237 33.539,65.617"
      + "C33.441,65.714 33.325,65.791 33.198,65.844C33.07,65.897 32.933,65.924 32.796,65.923"
      + "C32.658,65.923 32.521,65.895 32.394,65.842C32.266,65.789 32.151,65.711 32.054,65.613"
      + "C31.957,65.515 31.88,65.398 31.828,65.271C31.776,65.143 31.749,65.006 31.75,64.868"
      + "C31.751,64.73 31.779,64.594 31.833,64.467C31.887,64.34 31.965,64.225 32.064,64.128"
      + "C33.43,62.775 34.764,61.379 36.028,59.98Z",
    "M45.297,54.792C45.374,54.676 45.472,54.577 45.587,54.5"
      + "C45.702,54.423 45.832,54.369 45.968,54.343C46.104,54.316 46.243,54.316 46.379,54.344"
      + "C46.515,54.371 46.644,54.425 46.759,54.503C46.873,54.581 46.972,54.681 47.047,54.797"
      + "C47.123,54.912 47.175,55.042 47.201,55.179C47.226,55.315 47.224,55.455 47.196,55.59"
      + "C47.167,55.726 47.111,55.854 47.032,55.968C45.473,58.268 43.781,60.475 41.963,62.577"
      + "C41.781,62.787 41.523,62.916 41.246,62.936C40.969,62.956 40.695,62.865 40.485,62.683"
      + "C40.275,62.502 40.145,62.244 40.125,61.966C40.105,61.689 40.196,61.415 40.378,61.205"
      + "C42.142,59.166 43.785,57.024 45.297,54.792Z",
    "M35.576,4.638C32.203,3.129 28.549,2.348 24.854,2.346"
      + "C19.257,2.346 13.81,4.152 9.322,7.495C7.658,8.724 6.145,10.144 4.813,11.726"
      + "C4.725,11.833 4.616,11.92 4.494,11.984C4.372,12.048 4.238,12.088 4.1,12.1"
      + "C3.963,12.112 3.824,12.097 3.692,12.055C3.56,12.014 3.438,11.946 3.333,11.857"
      + "C3.227,11.768 3.14,11.659 3.077,11.536C3.013,11.414 2.975,11.28 2.963,11.142"
      + "C2.952,11.004 2.968,10.866 3.01,10.734C3.053,10.603 3.121,10.481 3.21,10.376"
      + "C4.648,8.668 6.282,7.136 8.077,5.809C11.5,3.264 15.458,1.53 19.65,0.739"
      + "C23.841,-0.053 28.158,0.119 32.274,1.24C33.697,1.627 35.087,2.123 36.433,2.725"
      + "C36.681,2.842 36.873,3.052 36.968,3.309C37.063,3.566 37.054,3.85 36.942,4.101"
      + "C36.83,4.351 36.624,4.547 36.369,4.648C36.113,4.748 35.829,4.744 35.576,4.638V4.638Z",
    "M47.004,12.66C46.785,12.83 46.506,12.906 46.23,12.871"
      + "C45.955,12.837 45.704,12.693 45.534,12.474C43.705,10.11 41.483,8.078 38.965,6.467"
      + "C38.731,6.318 38.566,6.081 38.507,5.809C38.447,5.538 38.498,5.254 38.648,5.019"
      + "C38.722,4.903 38.818,4.803 38.931,4.725C39.044,4.646 39.172,4.59 39.306,4.561"
      + "C39.578,4.501 39.862,4.552 40.096,4.702C42.815,6.442 45.215,8.636 47.19,11.189"
      + "C47.275,11.298 47.337,11.422 47.373,11.555C47.409,11.688 47.419,11.826 47.402,11.963"
      + "C47.385,12.1 47.341,12.231 47.272,12.351C47.204,12.471 47.113,12.576 47.004,12.66Z",
    "M47.017,22.119C46.887,22.163 46.749,22.182 46.612,22.173"
      + "C46.475,22.164 46.34,22.129 46.217,22.068C46.093,22.007 45.983,21.923 45.892,21.82"
      + "C45.801,21.716 45.731,21.596 45.687,21.466C44.209,17.113 41.405,13.333 37.669,10.656"
      + "C33.932,7.978 29.451,6.538 24.855,6.539C15.298,6.539 6.651,12.919 3.827,22.052"
      + "C3.819,22.077 3.811,22.102 3.801,22.126C3.518,22.822 3.186,23.496 2.808,24.145"
      + "C2.739,24.264 2.648,24.369 2.539,24.453C2.43,24.537 2.306,24.599 2.173,24.635"
      + "C2.04,24.671 1.901,24.681 1.765,24.663C1.628,24.645 1.497,24.601 1.377,24.532"
      + "C1.258,24.464 1.153,24.372 1.069,24.264C0.985,24.155 0.923,24.03 0.887,23.897"
      + "C0.851,23.764 0.842,23.626 0.859,23.489C0.877,23.353 0.921,23.221 0.99,23.102"
      + "C1.31,22.552 1.593,21.981 1.836,21.393C4.943,11.411 14.402,4.442 24.855,4.442"
      + "C29.889,4.442 34.796,6.019 38.888,8.951C42.98,11.882 46.051,16.022 47.67,20.788"
      + "C47.76,21.051 47.742,21.339 47.619,21.589C47.497,21.838 47.28,22.029 47.017,22.119Z",
    "M32.918,57.169C42.403,46.674 45.559,36.293 46.095,34.319"
      + "C46.896,31.391 47.078,28.328 46.627,25.326C46.606,25.19 46.612,25.051 46.645,24.917"
      + "C46.678,24.783 46.737,24.657 46.819,24.546C46.901,24.434 47.004,24.341 47.122,24.27"
      + "C47.241,24.198 47.372,24.151 47.508,24.131C47.644,24.111 47.784,24.117 47.917,24.151"
      + "C48.051,24.184 48.177,24.244 48.288,24.326C48.398,24.408 48.492,24.511 48.563,24.63"
      + "C48.633,24.748 48.68,24.88 48.7,25.016C49.194,28.305 48.995,31.66 48.118,34.868"
      + "C47.56,36.924 44.277,47.725 34.473,58.575C33.978,59.123 33.469,59.674 32.96,60.212"
      + "C32.769,60.414 32.506,60.532 32.228,60.54C31.95,60.548 31.68,60.445 31.478,60.254"
      + "C31.276,60.063 31.158,59.799 31.15,59.521C31.142,59.243 31.245,58.974 31.436,58.772"
      + "C31.934,58.245 32.433,57.705 32.918,57.169Z",
    "M24.462,65.491C25.797,64.319 27.116,63.1 28.383,61.868"
      + "C28.583,61.675 28.851,61.568 29.129,61.572C29.407,61.576 29.672,61.69 29.865,61.889"
      + "C30.059,62.089 30.166,62.357 30.162,62.635C30.158,62.913 30.044,63.178 29.845,63.371"
      + "C28.552,64.628 27.206,65.871 25.844,67.066C25.741,67.157 25.621,67.226 25.49,67.271"
      + "C25.36,67.315 25.222,67.333 25.085,67.324C24.947,67.315 24.813,67.279 24.69,67.218"
      + "C24.566,67.157 24.456,67.073 24.365,66.969C24.274,66.866 24.205,66.746 24.16,66.615"
      + "C24.116,66.485 24.098,66.347 24.107,66.21C24.116,66.073 24.152,65.938 24.213,65.815"
      + "C24.274,65.691 24.358,65.581 24.462,65.49V65.491Z",
    "M1.034,29.906C1.298,29.625 1.56,29.341 1.814,29.061"
      + "C4.496,26.092 5.637,23.203 5.8,22.766C6.406,20.771 7.325,18.885 8.523,17.178"
      + "C8.602,17.063 8.702,16.966 8.818,16.891C8.935,16.816 9.065,16.764 9.201,16.739"
      + "C9.337,16.715 9.477,16.717 9.612,16.747C9.748,16.777 9.876,16.833 9.989,16.913"
      + "C10.103,16.992 10.199,17.093 10.273,17.21C10.347,17.327 10.397,17.458 10.421,17.595"
      + "C10.444,17.731 10.44,17.871 10.409,18.006C10.378,18.141 10.32,18.268 10.24,18.381"
      + "C9.163,19.914 8.339,21.61 7.797,23.403C7.791,23.422 7.785,23.442 7.778,23.461"
      + "C7.559,24.058 6.318,27.203 3.369,30.466C3.107,30.757 2.835,31.051 2.561,31.342"
      + "C2.371,31.544 2.108,31.663 1.83,31.672C1.552,31.68 1.282,31.578 1.08,31.388"
      + "C0.877,31.197 0.759,30.934 0.75,30.656C0.742,30.378 0.844,30.109 1.034,29.906H1.034Z",
    "M29.525,11.354C26.632,10.566 23.587,10.524 20.673,11.233"
      + "C17.759,11.941 15.072,13.376 12.863,15.404C12.658,15.591 12.386,15.689 12.109,15.675"
      + "C11.831,15.662 11.57,15.539 11.383,15.334C11.196,15.128 11.098,14.856 11.111,14.579"
      + "C11.125,14.301 11.248,14.04 11.453,13.853C13.923,11.588 16.926,9.985 20.182,9.195"
      + "C23.438,8.404 26.842,8.451 30.075,9.331C40.672,12.21 46.95,23.172 44.072,33.769"
      + "C43.55,35.603 42.902,37.399 42.133,39.144C42.023,39.399 41.816,39.6 41.557,39.703"
      + "C41.299,39.805 41.01,39.801 40.755,39.691C40.5,39.581 40.299,39.373 40.197,39.115"
      + "C40.094,38.857 40.098,38.568 40.209,38.313C40.938,36.66 41.554,34.958 42.05,33.22"
      + "C44.624,23.738 39.006,13.929 29.525,11.354Z",
    "M18.765,64.821C22.708,61.621 26.399,58.124 29.807,54.358"
      + "C33.244,50.565 36.181,46.347 38.547,41.808C38.609,41.685 38.696,41.575 38.801,41.486"
      + "C38.907,41.396 39.029,41.328 39.16,41.286C39.292,41.244 39.431,41.228 39.569,41.24"
      + "C39.706,41.251 39.84,41.29 39.963,41.354C40.086,41.417 40.195,41.505 40.284,41.611"
      + "C40.372,41.717 40.439,41.839 40.481,41.971C40.522,42.103 40.537,42.242 40.524,42.38"
      + "C40.511,42.518 40.472,42.651 40.407,42.774C37.959,47.472 34.919,51.838 31.362,55.764"
      + "C27.882,59.609 24.113,63.181 20.086,66.448C19.87,66.624 19.594,66.706 19.317,66.677"
      + "C19.041,66.648 18.787,66.511 18.612,66.295C18.437,66.079 18.354,65.803 18.383,65.526"
      + "C18.412,65.25 18.549,64.996 18.765,64.821V64.821Z",
    "M11.771,24.745C11.618,25.189 10.165,29.199 6.48,33.277"
      + "C5.322,34.558 4.076,35.83 2.775,37.06C2.573,37.251 2.304,37.354 2.026,37.346"
      + "C1.888,37.342 1.753,37.311 1.627,37.255C1.502,37.199 1.388,37.118 1.294,37.019"
      + "C1.199,36.918 1.125,36.801 1.076,36.672C1.027,36.544 1.004,36.407 1.008,36.269"
      + "C1.011,36.132 1.042,35.996 1.099,35.87C1.155,35.745 1.235,35.631 1.335,35.537"
      + "C2.596,34.345 3.804,33.112 4.925,31.872C8.279,28.161 9.609,24.578 9.783,24.082"
      + "C10.759,20.839 12.749,17.995 15.463,15.969C18.176,13.943 21.468,12.841 24.854,12.827"
      + "C25.132,12.827 25.399,12.937 25.595,13.134C25.792,13.33 25.902,13.597 25.902,13.875"
      + "C25.902,14.153 25.792,14.42 25.595,14.616C25.399,14.813 25.132,14.923 24.854,14.923"
      + "C21.916,14.936 19.059,15.893 16.706,17.653C14.353,19.413 12.628,21.883 11.786,24.699"
      + "C11.781,24.714 11.776,24.73 11.771,24.745Z",
    "M32.651,47.465C32.571,47.578 32.471,47.673 32.354,47.747"
      + "C32.237,47.82 32.108,47.87 31.972,47.893C31.836,47.916 31.698,47.912 31.563,47.882"
      + "C31.429,47.851 31.302,47.795 31.19,47.715C31.077,47.636 30.982,47.535 30.909,47.418"
      + "C30.835,47.302 30.785,47.172 30.762,47.036C30.739,46.901 30.743,46.762 30.773,46.628"
      + "C30.804,46.493 30.861,46.367 30.94,46.254C35.918,39.222 37.697,33.247 38.004,32.121"
      + "C38.921,28.729 38.493,25.113 36.81,22.028C35.127,18.943 32.319,16.626 28.97,15.56"
      + "C28.705,15.476 28.485,15.291 28.356,15.044C28.228,14.797 28.203,14.51 28.287,14.245"
      + "C28.371,13.98 28.557,13.759 28.803,13.631C29.05,13.503 29.337,13.478 29.602,13.561"
      + "C33.467,14.79 36.708,17.463 38.65,21.024C40.592,24.583 41.085,28.756 40.026,32.67"
      + "C39.574,34.336 37.704,40.328 32.651,47.465Z",
    "M14.144,63.134C18.666,59.655 22.867,55.777 26.697,51.547"
      + "C27.305,50.875 27.904,50.179 28.478,49.48C28.565,49.373 28.673,49.284 28.794,49.219"
      + "C28.916,49.153 29.049,49.112 29.187,49.098C29.324,49.084 29.463,49.098 29.595,49.138"
      + "C29.727,49.178 29.85,49.243 29.957,49.331C30.064,49.419 30.152,49.527 30.217,49.649"
      + "C30.282,49.771 30.322,49.904 30.335,50.042C30.348,50.179 30.334,50.318 30.293,50.45"
      + "C30.253,50.582 30.186,50.704 30.098,50.811C29.503,51.535 28.882,52.256 28.252,52.953"
      + "C24.337,57.277 20.042,61.242 15.419,64.798C15.31,64.884 15.184,64.948 15.05,64.986"
      + "C14.917,65.024 14.776,65.034 14.638,65.017C14.5,65 14.367,64.956 14.246,64.886"
      + "C14.125,64.817 14.02,64.725 13.935,64.614C13.85,64.504 13.789,64.378 13.753,64.243"
      + "C13.718,64.108 13.71,63.968 13.729,63.83C13.749,63.693 13.795,63.56 13.867,63.44"
      + "C13.938,63.321 14.032,63.217 14.144,63.134Z",
    "M1.221,41.262C3.636,39.222 5.912,37.024 8.034,34.682"
      + "C8.788,33.848 9.496,32.973 10.155,32.061C10.318,31.837 10.563,31.687 10.837,31.643"
      + "C11.111,31.6 11.391,31.667 11.616,31.829C11.84,31.992 11.992,32.236 12.036,32.51"
      + "C12.081,32.784 12.015,33.064 11.854,33.289C11.15,34.262 10.394,35.196 9.589,36.088"
      + "C7.404,38.499 5.061,40.762 2.575,42.862C2.363,43.04 2.088,43.127 1.812,43.103"
      + "C1.536,43.079 1.281,42.947 1.102,42.736C0.923,42.524 0.835,42.25 0.857,41.974"
      + "C0.88,41.698 1.01,41.442 1.221,41.262H1.221Z",
    "M27.328,19.446C24.937,18.795 22.386,19.113 20.227,20.329"
      + "C18.068,21.544 16.474,23.561 15.79,25.943C15.787,25.954 15.783,25.965 15.78,25.975"
      + "C15.696,26.234 15.226,27.624 14.157,29.616C14.092,29.738 14.003,29.845 13.897,29.932"
      + "C13.79,30.019 13.668,30.085 13.536,30.124C13.404,30.164 13.266,30.177 13.129,30.164"
      + "C12.992,30.15 12.859,30.11 12.738,30.044C12.616,29.979 12.509,29.891 12.422,29.784"
      + "C12.335,29.678 12.269,29.555 12.23,29.423C12.19,29.292 12.177,29.153 12.19,29.016"
      + "C12.204,28.879 12.245,28.746 12.31,28.625C12.889,27.574 13.381,26.478 13.78,25.346"
      + "C14.624,22.423 16.589,19.952 19.247,18.471C21.905,16.99 25.04,16.621 27.97,17.442"
      + "C30.899,18.264 33.385,20.21 34.886,22.856C36.386,25.503 36.78,28.635 35.981,31.571"
      + "C35.554,33.141 33.027,41.417 25.142,50.142C23.455,52.008 21.66,53.837 19.806,55.578"
      + "C19.604,55.768 19.334,55.87 19.056,55.861C18.778,55.853 18.515,55.734 18.325,55.531"
      + "C18.135,55.329 18.032,55.059 18.041,54.781C18.05,54.503 18.169,54.24 18.371,54.05"
      + "C20.183,52.348 21.938,50.561 23.587,48.736C31.152,40.365 33.554,32.511 33.958,31.021"
      + "C34.611,28.607 34.28,26.033 33.037,23.863C31.794,21.692 29.741,20.104 27.328,19.446Z",
    "M10.325,60.764C11.947,59.575 13.6,58.261 15.237,56.86"
      + "C15.448,56.684 15.721,56.598 15.995,56.622C16.27,56.645 16.524,56.775 16.703,56.985"
      + "C16.882,57.194 16.972,57.465 16.952,57.74C16.933,58.015 16.806,58.271 16.599,58.453"
      + "C14.922,59.888 13.228,61.234 11.563,62.454C11.339,62.617 11.059,62.684 10.786,62.641"
      + "C10.512,62.598 10.267,62.449 10.103,62.225C9.939,62.002 9.87,61.723 9.912,61.449"
      + "C9.953,61.175 10.102,60.929 10.324,60.764H10.325Z",
    "M1.631,46.329C5.051,43.664 8.235,40.708 11.144,37.493"
      + "C16.063,32.05 17.697,26.874 17.795,26.554C18.321,24.687 19.566,23.104 21.256,22.152"
      + "C22.947,21.2 24.945,20.957 26.815,21.475C28.684,21.993 30.273,23.23 31.232,24.917"
      + "C32.192,26.603 32.444,28.6 31.935,30.472C31.897,30.61 31.813,30.904 31.674,31.331"
      + "C31.587,31.594 31.399,31.812 31.151,31.936C30.904,32.061 30.617,32.083 30.354,31.997"
      + "C30.09,31.91 29.872,31.723 29.746,31.477C29.62,31.23 29.597,30.943 29.682,30.68"
      + "C29.807,30.297 29.88,30.041 29.912,29.923C30.278,28.584 30.098,27.156 29.412,25.95"
      + "C28.726,24.744 27.589,23.859 26.252,23.49C24.915,23.121 23.486,23.297 22.278,23.979"
      + "C21.07,24.662 20.183,25.796 19.81,27.132C19.808,27.139 19.806,27.145 19.804,27.152"
      + "C19.732,27.39 17.982,33.054 12.7,38.899C9.707,42.205 6.434,45.245 2.916,47.985"
      + "C2.807,48.07 2.683,48.132 2.55,48.168C2.417,48.204 2.279,48.214 2.142,48.197"
      + "C2.006,48.18 1.874,48.136 1.754,48.068C1.635,48 1.53,47.909 1.445,47.8"
      + "C1.361,47.691 1.299,47.567 1.262,47.434C1.226,47.301 1.216,47.162 1.234,47.026"
      + "C1.251,46.889 1.295,46.757 1.363,46.638C1.431,46.518 1.522,46.413 1.631,46.329Z",
    "M7.179,57.87C9.801,56.003 15.016,51.968 20.477,45.926"
      + "C23.589,42.5 26.179,38.635 28.165,34.455C28.223,34.329 28.305,34.216 28.406,34.122"
      + "C28.508,34.028 28.627,33.956 28.757,33.908C28.887,33.86 29.025,33.839 29.163,33.845"
      + "C29.301,33.851 29.437,33.884 29.562,33.943C29.688,34.001 29.8,34.084 29.893,34.186"
      + "C29.986,34.289 30.058,34.408 30.105,34.539C30.151,34.669 30.172,34.807 30.165,34.945"
      + "C30.158,35.083 30.123,35.219 30.064,35.343C27.989,39.712 25.283,43.751 22.032,47.331"
      + "C16.438,53.521 11.087,57.66 8.396,59.577C8.169,59.738 7.888,59.803 7.614,59.757"
      + "C7.34,59.711 7.095,59.557 6.934,59.331C6.773,59.105 6.708,58.823 6.754,58.549"
      + "C6.8,58.275 6.953,58.03 7.18,57.869L7.179,57.87Z",
    "M4.656,54.524C7.139,52.767 12.093,48.949 17.366,43.115"
      + "C23.895,35.89 25.79,29.108 25.867,28.823C25.94,28.555 25.903,28.269 25.765,28.028"
      + "C25.627,27.786 25.399,27.61 25.131,27.537C24.863,27.464 24.576,27.5 24.335,27.639"
      + "C24.094,27.777 23.917,28.005 23.844,28.273C23.826,28.338 21.961,34.903 15.811,41.709"
      + "C15.288,42.287 14.745,42.87 14.198,43.44C14.103,43.541 13.989,43.621 13.863,43.678"
      + "C13.736,43.734 13.6,43.765 13.462,43.768C13.323,43.771 13.186,43.747 13.057,43.697"
      + "C12.928,43.647 12.81,43.572 12.71,43.476C12.611,43.381 12.531,43.266 12.476,43.139"
      + "C12.42,43.012 12.391,42.876 12.388,42.738C12.386,42.599 12.411,42.462 12.462,42.333"
      + "C12.513,42.205 12.589,42.088 12.686,41.989C13.219,41.433 13.747,40.867 14.256,40.304"
      + "C20.02,33.925 21.808,27.772 21.823,27.717C21.932,27.318 22.118,26.945 22.371,26.619"
      + "C22.624,26.292 22.939,26.019 23.298,25.814C23.656,25.61 24.052,25.478 24.461,25.426"
      + "C24.871,25.374 25.287,25.403 25.685,25.512C26.083,25.621 26.456,25.807 26.783,26.06"
      + "C27.109,26.313 27.382,26.627 27.587,26.986C27.792,27.344 27.924,27.74 27.976,28.149"
      + "C28.028,28.559 27.999,28.975 27.89,29.373C27.807,29.678 25.782,36.929 18.921,44.521"
      + "C13.513,50.505 8.42,54.429 5.866,56.236C5.754,56.317 5.627,56.375 5.492,56.407"
      + "C5.357,56.438 5.217,56.443 5.08,56.42C4.944,56.397 4.813,56.348 4.696,56.274"
      + "C4.578,56.201 4.477,56.105 4.397,55.992C4.317,55.878 4.26,55.751 4.23,55.615"
      + "C4.199,55.48 4.196,55.34 4.22,55.204C4.244,55.068 4.295,54.937 4.37,54.821"
      + "C4.445,54.704 4.542,54.604 4.656,54.525V54.524Z",
    "M2.748,50.741C3.347,50.305 3.976,49.828 4.617,49.323"
      + "C6.321,47.979 8.03,46.506 9.696,44.944C9.796,44.848 9.915,44.773 10.044,44.724"
      + "C10.173,44.674 10.311,44.65 10.449,44.654C10.587,44.658 10.723,44.689 10.85,44.746"
      + "C10.976,44.803 11.09,44.884 11.184,44.985C11.279,45.086 11.353,45.204 11.401,45.334"
      + "C11.45,45.464 11.472,45.602 11.467,45.74C11.462,45.878 11.43,46.014 11.372,46.14"
      + "C11.314,46.265 11.232,46.379 11.13,46.472C9.421,48.076 7.666,49.589 5.914,50.969"
      + "C5.252,51.491 4.602,51.984 3.981,52.436C3.87,52.519 3.743,52.578 3.609,52.612"
      + "C3.475,52.645 3.335,52.652 3.198,52.631C3.061,52.61 2.93,52.562 2.812,52.49"
      + "C2.693,52.418 2.59,52.323 2.509,52.211C2.428,52.099 2.369,51.972 2.337,51.838"
      + "C2.305,51.703 2.3,51.563 2.322,51.426C2.344,51.29 2.393,51.159 2.466,51.041"
      + "C2.54,50.924 2.635,50.822 2.748,50.741V50.741Z",
  ]

  var body: some View {
    ZStack {
      ForEach(Self.pathData, id: \.self) { data in
        VectorPath(data, viewport: Self.viewport)
          .fill(theme.colors.content.copy(alpha: Self.fillAlpha))
      }
    }
    .compositingGroup()
  }
}

#Preview("LoginView PIN") {
  LoginContent(
    state: LogInUiState(isLoading: false, showPinInput: true, pinLength: 2),
    onPinChange: { _ in }, onPinResetHandled: {}, onSwitchToPin: {}, onFingerprintClicked: {},
    onWrongPinModalDismissed: {}
  )
  .nyxTheme()
}

#Preview("LoginView wrong PIN") {
  LoginContent(
    state: LogInUiState(
      isLoading: false, showPinInput: true, showError: true,
      errorMessage: "Wrong PIN · 3 tries left", remainingAttempts: 3),
    onPinChange: { _ in }, onPinResetHandled: {}, onSwitchToPin: {}, onFingerprintClicked: {},
    onWrongPinModalDismissed: {}
  )
  .nyxTheme()
}

#Preview("LoginView locked out") {
  LoginContent(
    state: LogInUiState(
      isLoading: false, showPinInput: true, isLockedOut: true,
      lockoutMessage: LogInViewModel.lockoutMessage("45 seconds"), lockoutTimeOnly: "45 seconds",
      remainingAttempts: 0, showWrongPinModal: true),
    onPinChange: { _ in }, onPinResetHandled: {}, onSwitchToPin: {}, onFingerprintClicked: {},
    onWrongPinModalDismissed: {}
  )
  .nyxTheme()
}

#Preview("LoginView fingerprint") {
  LoginContent(
    state: LogInUiState(isLoading: false, biometricsEnabled: true),
    onPinChange: { _ in }, onPinResetHandled: {}, onSwitchToPin: {}, onFingerprintClicked: {},
    onWrongPinModalDismissed: {}
  )
  .nyxTheme()
}
