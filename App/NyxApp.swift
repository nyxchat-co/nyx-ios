import NyxAppCore
import SwiftUI

/// The app entry point: the app delegate of NyxAppCore, and one window that shows its shell, or
/// the start's error when the delegate made none.
@main
struct NyxApp: App {
  @UIApplicationDelegateAdaptor(NyxAppDelegate.self) private var delegate

  var body: some Scene {
    WindowGroup {
      if let shell = delegate.shell {
        AppRootView(shell: shell)
      } else {
        AppStartFailedView()
      }
    }
  }
}
