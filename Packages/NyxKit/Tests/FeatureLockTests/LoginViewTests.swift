import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureLock
@testable import NyxDesignSystem

/// The login screen's greeting: Android's `getTimeBasedGreeting` in `LogInScreen.kt`, which has no
/// Android test. The screen no longer shows the biometric prompt itself: it is the biometric
/// vault's (`BiometricVaultImplTests`, and `LogInViewModelTests` for what the screen does with its
/// answers), so the three tests of the screen's old prompt helper (`should show the prompt with its
/// reason and cancel title, and report a biometric it accepted`, `should report every other ending
/// of the prompt alike, as Android's callback does` and `should not show the prompt on a device that
/// cannot authenticate`) went with it.
@MainActor
@Suite
struct LoginViewTests {
  @Test(
    "should greet by the hour: morning from 5 to 11, afternoon from 12 to 16, evening otherwise",
    arguments: [
      (0, L10nKey.greetingGoodEvening), (4, .greetingGoodEvening), (5, .greetingGoodMorning),
      (11, .greetingGoodMorning), (12, .greetingGoodAfternoon), (16, .greetingGoodAfternoon),
      (17, .greetingGoodEvening), (23, .greetingGoodEvening),
    ])
  func greeting(hour: Int, key: L10nKey) {
    #expect(LoginGreeting.key(forHour: hour) == key)
  }

  @Test("should read every path of the fingerprint drawable")
  func fingerprintDrawable() {
    #expect(FingerprintIcon.pathData.count == 20)
    for data in FingerprintIcon.pathData {
      #expect(VectorPath.parse(data)?.isEmpty == false)
    }
  }

  @Test("should greet with no name: the screen is drawn before the vault is open")
  func greetingText() {
    #expect(LoginGreeting.text(hour: 9) == L10n.string(.greetingGoodMorning))
    #expect(LoginGreeting.text(hour: 20) == L10n.string(.greetingGoodEvening))
  }

  @Test("should word the lockout modal: account locked, closed only by its button")
  func lockoutModal() {
    let modal = LoginModal(
      LogInUiState(
        isLoading: false, showPinInput: true, isLockedOut: true,
        lockoutTimeOnly: "2 minutes", remainingAttempts: 0, showWrongPinModal: true))

    #expect(modal.isVisible)
    #expect(modal.titleKey == .loginAccountLocked)
    #expect(modal.title == L10n.string(.loginAccountLocked))
    #expect(modal.messageKey == .modalAccountLockedMessage)
    #expect(modal.message == L10n.string(.modalAccountLockedMessage, "2 minutes"))
    #expect(!modal.isDismissible)
    #expect(!modal.showsPinPad)
  }

  @Test("should let the last-attempt warning be closed by its button and by a tap outside")
  func lastAttemptModal() {
    let modal = LoginModal(
      LogInUiState(
        isLoading: false, showPinInput: true, remainingAttempts: 1,
        showWrongPinModal: true))

    #expect(modal.isVisible)
    #expect(modal.titleKey == .securityWarningTitle)
    #expect(modal.messageKey == .modalWarningLastAttempt)
    #expect(modal.message == L10n.string(.modalWarningLastAttempt))
    #expect(modal.isDismissible)
    #expect(modal.showsPinPad)
    #expect(!LoginModal(LogInUiState(isLoading: false)).isVisible)
  }
}
