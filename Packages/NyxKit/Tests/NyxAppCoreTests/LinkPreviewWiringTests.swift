import FeatureSettings
import NyxData
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxAppCore
@testable import NyxAttachments

/// What the composition root wires for link previews, acted on through the container and the
/// shell: the Settings switch is the container's setting repository, and the thumbnail of a
/// preview is read behind the session check.
/// nyx-android's Hilt modules have no tests of their own, so these are iOS's.
@MainActor
@Suite("Link preview wiring", .timeLimit(.minutes(1)))
struct LinkPreviewWiringTests {
  @Test(
    "the Settings switch is wired to the container's repository, and what it shows is what is stored"
  )
  func theSwitchIsWiredToTheContainersRepository() async throws {
    // The unit-test host has no Keychain entitlement, so a write may be refused: the switch then
    // moves back, and the stored value is unreadable. Either way the two agree.
    let harness = try ContainerHarness()
    let container = harness.container
    let shell = AppShell(container: container)
    let router = shell.router
    router.start()
    router.setStartDestination(Destinations.home)
    let home = try #require(router.stack?.current)
    let repository = container.linkPreviewSettingRepository
    defer { try? repository.setEnabled(false) }
    let viewModel = shell.settingsViewModel(home)

    viewModel.onLinkPreviewToggled(true)

    #expect(viewModel.state.isLinkPreviewEnabled == ((try? repository.isEnabled()) ?? false))
  }

  @Test("the thumbnail of a link preview is not read while the session is closed")
  func theThumbnailIsReadBehindTheSessionCheck() async throws {
    let container = try ContainerHarness().container

    await #expect(throws: AttachmentViewError.self) {
      _ = try await container.attachmentViewStore.linkPreviewThumb("message-1")
    }
    #expect(!container.isSessionOpened, "the read did not open the database")
  }
}
