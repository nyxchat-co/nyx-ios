import Testing

@testable import NyxAppCore

/// nyx-android's `NavigationEventTest`: what each `NavigationEvent` does to the back stack, the
/// gate rule among it. `BackStack` stands for the `TestNavHostController`.
struct NavigationEventTests {
  @Test("should leave only the login screen when the app locks after a login")
  func lockAfterLogin() {
    // Given - a set-up install opens on the PIN, and the user goes from the chat list into a
    // conversation
    var stack = BackStack(startRoute: Destinations.login)
    stack.handle(.navigateAndClearStack(route: Destinations.home))
    stack.handle(.navigate(route: Destinations.chatRoute("c1")))

    // When - the app lock
    stack.handle(.navigateAndClearStack(route: Destinations.login))

    // Then
    #expect(stack.screenRoutes == [Destinations.login])
  }

  @Test("should leave only the login screen when the app locks after setup")
  func lockAfterSetup() {
    // Given - a fresh install goes through setup and About you clear the stack to HOME
    var stack = BackStack(startRoute: Destinations.welcome)
    for route in [
      Destinations.pinCodeSetUp, Destinations.appearanceSetup, Destinations.biometrics,
      Destinations.aboutYou,
    ] {
      stack.handle(.navigate(route: route))
    }
    stack.handle(.navigateAndClearStack(route: Destinations.home))

    // When - the app lock
    stack.handle(.navigateAndClearStack(route: Destinations.login))

    // Then
    #expect(stack.screenRoutes == [Destinations.login])
  }

  @Test("should give system Back nothing to return to on the login screen after the lock")
  func noBackAfterLock() {
    // Given
    var stack = BackStack(startRoute: Destinations.login)
    stack.handle(.navigateAndClearStack(route: Destinations.home))

    // When - the app lock
    stack.handle(.navigateAndClearStack(route: Destinations.login))

    // Then - the stack has nothing under the login screen to swipe back to
    #expect(stack.screenRoutes == [Destinations.login])
    #expect(stack.previous == nil)
  }

  @Test("should clear the stack to HOME at login as before")
  func clearToHomeAtLogin() {
    // Given
    var stack = BackStack(startRoute: Destinations.login)

    // When - the PIN is accepted
    stack.handle(.navigateAndClearStack(route: Destinations.home))

    // Then
    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test("should not pop the login screen to reach a screen under it")
  func keepLoginOverHome() {
    // Given - HOME under the login screen, as a lock that did not clear the stack leaves it
    var stack = BackStack(startRoute: Destinations.login)
    stack.handle(.navigateAndClearStack(route: Destinations.home))
    stack.handle(.navigate(route: Destinations.login))

    // When
    stack.handle(.popUpTo(route: Destinations.home))

    // Then
    #expect(stack.current?.route == Destinations.login)
    #expect(stack.screenRoutes == [Destinations.home, Destinations.login])
  }

  @Test("should not pop welcome off the stack")
  func keepWelcome() {
    // Given
    var stack = BackStack(startRoute: Destinations.welcome)
    stack.handle(.navigate(route: Destinations.pinCodeSetUp))

    // When
    stack.handle(.popUpTo(route: Destinations.welcome, inclusive: true))

    // Then
    #expect(stack.screenRoutes == [Destinations.welcome, Destinations.pinCodeSetUp])
  }

  @Test("should still pop back to HOME from a signed-in screen")
  func popToHome() {
    // Given
    var stack = BackStack(startRoute: Destinations.login)
    stack.handle(.navigateAndClearStack(route: Destinations.home))
    stack.handle(.navigate(route: Destinations.chatRoute("c1")))

    // When
    stack.handle(.popUpTo(route: Destinations.home))

    // Then
    #expect(stack.screenRoutes == [Destinations.home])
  }
}

// MARK: - The park and the resume (iOS only)

extension NavigationEventTests {
  @Test("should leave the subscription step to Home after a lock, never put it back")
  func lockOnSetupStep() {
    var stack = BackStack(startRoute: Destinations.login)
    stack.handle(.navigateAndClearStack(route: Destinations.setupSubscription))

    stack.handle(.parkToLogin)
    stack.handle(.restoreParked(fallback: Destinations.home))

    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test("should keep the screens aside at the park and put them back as new entries at the resume")
  func parkAndRestore() {
    // Given - the user in a conversation
    var stack = BackStack(startRoute: Destinations.login)
    stack.handle(.navigateAndClearStack(route: Destinations.home))
    stack.handle(.navigate(route: Destinations.chatRoute("c1")))
    let before = stack.entries

    // When - the session parks
    stack.handle(.parkToLogin)

    // Then - only the login screen shows
    #expect(stack.screenRoutes == [Destinations.login])
    #expect(stack.previous == nil)

    // When - it resumes
    stack.handle(.restoreParked(fallback: Destinations.home))

    // Then - the same screens, as entries of their own
    #expect(stack.routes == before.map(\.route))
    #expect(Set(stack.entries.map(\.id)).isDisjoint(with: before.map(\.id)))
  }

  @Test("should pop the kept screens too, so a tap while parked resumes on the main screen")
  func popWhileParked() {
    var stack = BackStack(startRoute: Destinations.login)
    stack.handle(.navigateAndClearStack(route: Destinations.home))
    stack.handle(.navigate(route: Destinations.chatRoute("c1")))
    stack.handle(.parkToLogin)

    stack.handle(.popUpTo(route: Destinations.home))
    #expect(stack.screenRoutes == [Destinations.login])

    stack.handle(.restoreParked(fallback: Destinations.home))
    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test(
    "should drop the kept screens at any other clear of the stack",
    arguments: [Destinations.home, Destinations.login, Destinations.welcome])
  func clearDropsTheParkedScreens(_ route: String) {
    var stack = BackStack(startRoute: Destinations.login)
    stack.handle(.navigateAndClearStack(route: Destinations.home))
    stack.handle(.navigate(route: Destinations.chatRoute("c1")))
    stack.handle(.parkToLogin)

    stack.handle(.navigateAndClearStack(route: route))
    stack.handle(.restoreParked(fallback: Destinations.home))

    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test("should keep nothing from the hidden chats on up aside, as the park hides them again")
  func parkLeavesTheHiddenChats() {
    var stack = BackStack(startRoute: Destinations.login)
    stack.handle(.navigateAndClearStack(route: Destinations.home))
    stack.handle(.navigate(route: Destinations.hiddenChats))
    stack.handle(.navigate(route: Destinations.chatRoute("hidden")))

    stack.handle(.parkToLogin)
    stack.handle(.restoreParked(fallback: Destinations.home))

    #expect(stack.screenRoutes == [Destinations.home])
  }

  @Test("should keep no gate aside, and resume on the fallback when nothing else was kept")
  func parkOnTheLoginScreen() {
    var stack = BackStack(startRoute: Destinations.login)

    stack.handle(.parkToLogin)
    stack.handle(.restoreParked(fallback: Destinations.home))

    #expect(stack.screenRoutes == [Destinations.home])
  }
}
