import CoreGraphics
import FeatureSettings
import NyxAttachments
import NyxData
import NyxDesignSystem
import NyxDomain
import NyxTestSupport
import Testing
import UIKit

@testable import NyxAppCore

/// What the composition root wires for the keyboards of other apps and the passcode warning, acted
/// on through the container and the shell. nyx-android's Hilt modules have no tests of their own,
/// so these are iOS's.
@MainActor
@Suite("Keyboard and passcode wiring", .timeLimit(.minutes(1)))
struct KeyboardAndLockWiringTests {
  @Test("the Settings switch is wired to the container's incognito keyboard repository")
  func theSwitchIsWiredToTheContainersRepository() async throws {
    // The unit-test host has no Keychain entitlement, so a write may be refused: the switch then
    // moves back, and the stored value is unreadable. Either way the two agree.
    let container = try ContainerHarness().container
    let shell = AppShell(container: container)
    shell.router.start()
    shell.router.setStartDestination(Destinations.home)
    let home = try #require(shell.router.stack?.current)
    let repository = container.incognitoKeyboardSettingRepository
    defer { try? repository.setEnabled(false) }
    let viewModel = shell.settingsViewModel(home)

    viewModel.onIncognitoKeyboardToggled(true)

    #expect(viewModel.state.isIncognitoKeyboardEnabled == ((try? repository.isEnabled()) ?? false))
  }

  @Test(
    "the app has one policy, which refuses a keyboard of another app only while a composer blocks")
  func theContainerHasOnePolicy() throws {
    let container = try ContainerHarness().container
    let policy = container.thirdPartyKeyboardPolicy
    #expect(policy === container.thirdPartyKeyboardPolicy)

    #expect(policy.allows(.keyboard))
    policy.beginBlocking()
    #expect(!policy.allows(.keyboard))
    #expect(policy.allows(.init(rawValue: "com.apple.widgetkit-extension")))
    policy.endBlocking()
    #expect(policy.allows(.keyboard))
  }

  @Test("the screens that warn about a missing passcode read the container's lock state")
  func theScreensReadTheLockState() throws {
    let container = try ContainerHarness().container
    let shell = AppShell(container: container)
    shell.router.start()
    shell.router.setStartDestination(Destinations.home)
    let home = try #require(shell.router.stack?.current)

    let expected = container.deviceLockState.hasSecureLockScreen()

    #expect(shell.aboutYouViewModel(home).state.showNoScreenLockWarning == !expected)
    #expect(shell.restoreFileViewModel(home).showNoScreenLockWarning == !expected)
    #expect(shell.restoreTransferViewModel(home).showNoScreenLockWarning == !expected)
  }

  @Test("the app delegate answers the system with the container's policy, for keyboards alone")
  func theDelegateConsultsThePolicy() throws {
    let container = try ContainerHarness().container
    let delegate = NyxAppDelegate(made: (container, AppShell(container: container)))
    let policy = container.thirdPartyKeyboardPolicy
    let other = UIApplication.ExtensionPointIdentifier(rawValue: "com.apple.widgetkit-extension")
    func allows(_ point: UIApplication.ExtensionPointIdentifier) -> Bool {
      delegate.application(.shared, shouldAllowExtensionPointIdentifier: point)
    }

    #expect(allows(.keyboard))
    policy.beginBlocking()
    #expect(!allows(.keyboard))
    #expect(allows(other))
    policy.endBlocking()
    #expect(allows(.keyboard))
  }

  @Test("the app delegate has nothing to block when no container was made")
  func theDelegateWithNoContainerAllows() {
    let delegate = NyxAppDelegate(made: nil)

    #expect(delegate.application(.shared, shouldAllowExtensionPointIdentifier: .keyboard))
  }

  @Test("the root view hands the container's policy and image loader to every screen")
  func theRootViewSetsTheEnvironment() throws {
    let sources = try AppSources.read()
    let root = try #require(sources.first { $0.key.hasSuffix("Shell/AppRootView.swift") }?.value)
    let code = blankComments(root)

    // Without the policy in the environment a composer's block is a silent no-op
    #expect(
      code.contains(
        ".environment(\\.thirdPartyKeyboardPolicy, shell.container.thirdPartyKeyboardPolicy)"))
    #expect(
      code.contains(".environment(\\.remoteImageLoader, shell.container.remoteImageLoader)"))
    // Without it the date pickers follow the phone's language
    #expect(code.contains(".appLocale()"))
  }

  @Test("the app lock empties the organisation logos with the attachments' images")
  func theLockEmptiesTheLogos() throws {
    let container = try ContainerHarness().container
    let url = try #require(URL(string: "https://mediator.nyxchat.co/orgs/acme/logo.png"))
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = try #require(
      UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4), format: format)
        .image { _ in }.cgImage)
    container.orgLogoCache.put(image, for: url, side: 20)
    #expect(container.orgLogoCache.image(for: url, side: 20) != nil)

    container.transferLockCleanup.onLocked()

    #expect(container.orgLogoCache.image(for: url, side: 20) == nil)
  }
}

/// A picture cache that counts the times it was emptied.
private final class CountingImageCache: AttachmentImageCacheCleanup, @unchecked Sendable {
  var clears = 0
  @MainActor func clear() { clears += 1 }
}

@MainActor
struct ImageCachesCleanupTests {
  @Test("it empties every cache it holds")
  func emptiesEach() {
    let first = CountingImageCache()
    let second = CountingImageCache()

    ImageCachesCleanup(caches: [first, second]).clear()

    #expect(first.clears == 1)
    #expect(second.clears == 1)
  }
}
