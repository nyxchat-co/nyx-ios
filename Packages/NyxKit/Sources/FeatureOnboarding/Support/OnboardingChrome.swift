import SwiftUI

extension View {
  /// The screen chrome of an onboarding step: no navigation bar, as Android has no app bar there,
  /// and no way back, as Android's `BackHandler` swallows the back press.
  ///
  /// The bar is hidden (`.toolbar(.hidden, for: .navigationBar)`), as `ChangePinScreen` hides it,
  /// so no empty bar sits above the content. Hiding the back button as well
  /// (`navigationBarBackButtonHidden()`) turns off the edge swipe that would go back, which a
  /// hidden bar alone may leave on.
  func onboardingStepChrome() -> some View {
    navigationBarBackButtonHidden()
      .toolbar(.hidden, for: .navigationBar)
  }
}
