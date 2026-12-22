import FeatureSettings
import NyxTestSupport
import Testing

@testable import NyxAppCore

/// The Settings tab's saved state (`SettingsSavedState`), the port of the `SavedStateHandle` of the
/// HOME back stack entry: kept as long as that entry, so a rename draft survives the tab's view
/// model being made again, and dropped with the entry when the stack is cleared to the login (a
/// lock or a logout), as `navigateAndClearStack(LOGIN)` clears it on Android.
@MainActor
@Suite("SettingsSavedState", .timeLimit(.minutes(1)))
struct SettingsSavedStateTests {
  @Test("a rename draft does not outlive the HOME entry once the stack is cleared to the login")
  func draftGoesWithTheHomeEntry() async throws {
    let harness = try ContainerHarness()
    let container = harness.container
    let shell = AppShell(container: container)
    let router = shell.router
    router.start()
    router.setStartDestination(Destinations.home)
    let home = try #require(router.stack?.current)

    // A rename in progress, kept by the entry for the next view model of the tab
    shell.settingsViewModel(home).onDisplayNameDraftChanged("Draft")
    let saved = shell.screen(home) { SettingsSavedState() }
    #expect(saved.displayNameDraft == "Draft")
    #expect(shell.screen(home) { SettingsSavedState() } === saved)

    // The lock clears the stack to the login, and the next PIN opens a new HOME entry
    let applied = router.eventsApplied
    container.navigationHandler.navigateAndClearStack(Destinations.login)
    container.navigationHandler.navigateAndClearStack(Destinations.home)
    #expect(await waitUntil { router.eventsApplied == applied + 2 })
    let nextHome = try #require(router.stack?.current)
    try #require(nextHome.id != home.id && nextHome.destination == .home)

    // The new entry's view model writes a state of the new entry's, which starts empty
    let next = shell.screen(nextHome) { SettingsSavedState() }
    #expect(next !== saved)
    #expect(next.displayNameDraft == nil && next.isEditingName == nil)
    shell.settingsViewModel(nextHome).onDisplayNameDraftChanged("Second")
    #expect(next.displayNameDraft == "Second")
    #expect(saved.displayNameDraft == "Draft")
  }
}
