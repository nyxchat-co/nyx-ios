import NyxDomain
import Testing

@testable import FeatureLock
@testable import NyxAppCore

/// The shipping container hands the login's pad and the call's one `LoginPads`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LoginPadsWiringTests {
  @Test("the login's pad and the call's share the pads, the call's over the login's")
  func oneForBoth() throws {
    let shell = AppShell(container: try ContainerHarness().container)

    let call = shell.callPinViewModel()
    let login = shell.logInViewModel(
      BackStackEntry(id: 1, route: Destinations.login, destination: .login))

    #expect(call.pads === shell.container.loginPads)
    #expect(login.pads === shell.container.loginPads)
    #expect(call.isOverCall)
    #expect(!login.isOverCall)
  }
}
