import FeatureChats
import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxShareCore
import NyxTestSupport
import Testing

@testable import NyxAppCore

/// When a waiting share opens "Share to", and how the picker and the chat hand the user on: the
/// navigation half of nyx-android's share flow (`Navigation.kt`, `NavigationInviteGateTest`).
struct ShareTargetGateTests {
  @Test("a waiting share opens the picker from a normal route")
  func opensFromANormalRoute() {
    #expect(ShareTargetGate.shouldOpen(shareWaiting: true, route: Destinations.home))
    #expect(ShareTargetGate.shouldOpen(shareWaiting: true, route: Destinations.newContact))
  }

  @Test("nothing waiting, or already on the picker, opens nothing")
  func nothingWaitingOrAlreadyThere() {
    #expect(!ShareTargetGate.shouldOpen(shareWaiting: false, route: Destinations.home))
    #expect(!ShareTargetGate.shouldOpen(shareWaiting: true, route: Destinations.shareTarget))
  }

  @Test("before onboarding is done, or under the lock, nothing opens")
  func nothingOpensBeforeOnboardingIsDone() {
    for route in [Destinations.login, Destinations.welcome, Destinations.pinCodeSetUp, nil] {
      #expect(!ShareTargetGate.shouldOpen(shareWaiting: true, route: route), "\(route ?? "nil")")
    }
  }

  @Test("a share opens from every route past onboarding but the picker itself")
  func opensFromEveryRoutePastOnboarding() {
    for route in Destinations.postOnboardingRoutes where route != Destinations.shareTarget {
      #expect(ShareTargetGate.shouldOpen(shareWaiting: true, route: route), "\(route)")
    }
  }

  @Test("the picker is a screen past onboarding, so the group invite modal may show over it")
  func pickerIsPastOnboarding() {
    #expect(Destinations.postOnboardingRoutes.contains(Destinations.shareTarget))
    #expect(AppDestination(route: Destinations.shareTarget) == .shareTarget)
    #expect(AppDestination.shareTarget.pattern == Destinations.shareTarget)
  }
}

/// The back stack through the picker.
struct ShareStackTests {
  @Test("the picker opens on top of the current screen, once, and pops nothing")
  func opensOnTopWithoutPopping() {
    var stack = BackStack(startRoute: Destinations.home)
    stack.handle(ScreenNavigation.openChat("c1"))

    stack.handle(ScreenNavigation.shareTargetScreen)
    stack.handle(ScreenNavigation.shareTargetScreen)

    #expect(
      stack.routes == [Destinations.home, Destinations.chatRoute("c1"), Destinations.shareTarget])
  }

  @Test(
    "the picked conversation's chat takes the picker's place, so Back leaves for the screen below")
  func chatReplacesThePicker() {
    var stack = BackStack(startRoute: Destinations.home)
    stack.handle(ScreenNavigation.shareTargetScreen)

    stack.handle(ScreenNavigation.shareTarget(.openChat(conversationId: "c1")))
    #expect(stack.routes == [Destinations.home, Destinations.chatRoute("c1")])

    stack.handle(ScreenNavigation.back)
    #expect(stack.routes == [Destinations.home])
  }

  @Test("Back from the picker leaves for the screen below")
  func backLeavesThePicker() {
    var stack = BackStack(startRoute: Destinations.home)
    stack.handle(ScreenNavigation.shareTargetScreen)

    stack.handle(ScreenNavigation.shareTarget(.navigateBack))

    #expect(stack.routes == [Destinations.home])
  }
}

/// What the shell does with a waiting share as the screens change.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ShareShellTests {
  private let clock = ManualClock(wallMillis: 0)
  private let share: PendingShareStore
  private let shell: AppShell

  /// A shell over a container whose stores read the test's clock, started on the login screen of
  /// a returning user.
  init() throws {
    let harness = try ContainerHarness()
    let share = PendingShareStore(clock: clock)
    _ = harness.container.singles.value("pendingShareStore") { share }
    self.share = share
    shell = AppShell(container: harness.container)
    shell.router.setStartDestination(Destinations.login)
    shell.start()
  }

  private var routes: [String] { shell.router.stack?.routes ?? [] }
  private let content = SharedContent(media: ["nyx-pick://a"], text: "hello")

  private func unlock() async {
    shell.container.navigationHandler.send(ScreenNavigation.loginSucceeded)
    #expect(await waitUntil { routes == [Destinations.home] })
    shell.openShareTargetIfNeeded()
    await settle()
  }

  @Test("a share offered under the lock opens nothing until the unlock, then the picker once")
  func shareWaitsForTheUnlock() async {
    share.offer(content)
    await settle()
    shell.openShareTargetIfNeeded()
    await settle()
    #expect(routes == [Destinations.login])

    await unlock()
    #expect(await waitUntil { routes == [Destinations.home, Destinations.shareTarget] })

    shell.openShareTargetIfNeeded()
    shell.openShareTargetIfNeeded()
    await settle()
    #expect(routes == [Destinations.home, Destinations.shareTarget])
  }

  @Test("a share cancelled before the unlock opens nothing")
  func cancelledShareOpensNothing() async {
    share.offer(content)
    await settle()
    share.cancel()

    await unlock()

    #expect(routes == [Destinations.home])
  }
}

/// The app's side of the hand-over from the share extension.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct StagedShareIntakeTests {
  private let harness: ContainerHarness
  private let inbox: ShareInbox
  private let picks: PickedFiles
  private let store = PendingShareStore()
  private let signedIn = ShareTestBox(true)
  private let qrErrors = RecordingQrErrorProvider()
  private let scratch = TemporaryFolder("StagedShare")
  private let notifications = RecordingHandoffCenter()

  init() throws {
    harness = try ContainerHarness()
    inbox = try #require(harness.platform.shareInbox)
    picks = harness.container.pickedFiles
    try FileManager.default.createDirectory(at: scratch.url, withIntermediateDirectories: true)
  }

  private func intake(
    startCleanup: StartCleanup = StartCleanup(),
    isSignedIn: (@MainActor @Sendable () -> Bool)? = nil
  ) -> StagedShareIntake {
    let signedIn = signedIn
    return StagedShareIntake(
      inbox: inbox, files: picks, pending: store,
      isSignedIn: isSignedIn ?? { signedIn.value }, startCleanup: startCleanup,
      qrErrorProvider: qrErrors, handoff: ShareHandoff(center: notifications))
  }

  private func file(_ name: String, _ text: String = "bytes") throws -> URL {
    let url = scratch.url.appending(path: name, directoryHint: .notDirectory)
    try Data(text.utf8).write(to: url)
    return url
  }

  private func stage(text: String? = "hi") throws {
    try inbox.stage(
      text: text,
      files: [
        .init(file: try file("a.png"), route: .media, name: "a.png", mediaType: "image/png"),
        .init(
          file: try file("b.pdf"), route: .document, name: "b.pdf", mediaType: "application/pdf"),
      ])
  }

  private func offered() async -> SharedContent? {
    for await content in store.awaitingTarget { return content }
    return nil
  }

  @Test("a staged share is taken once and offered with its files as the app's own picks")
  func takenOnce() async throws {
    try stage()

    await intake().claimIfNeeded()

    let content = try #require(await offered())
    #expect(content.text == "hi")
    #expect(content.media.count == 1 && content.documents.count == 1)
    #expect(content.media.allSatisfy(PickedFiles.isPickUri))
    #expect(picks.describe(content.media[0]).displayName == "a.png")
    #expect(picks.describe(content.media[0]).mediaType == "image/png")
    #expect(picks.describe(content.documents[0]).displayName == "b.pdf")
    #expect(picks.count == 2)
    #expect(inbox.claim() == nil)
  }

  @Test("a taken share takes its notification back, and a locked claim leaves it waiting")
  func takingWithdrawsTheNotification() async throws {
    try stage()
    await ShareHandoff(center: notifications).announce()
    signedIn.set(false)
    let intake = intake()

    await intake.claimIfNeeded()
    #expect(notifications.waiting == [ShareHandoff.identifier])

    signedIn.set(true)
    await intake.claimIfNeeded()
    #expect(notifications.waiting.isEmpty)
    #expect(await offered() != nil)
  }

  @Test("a notification with no fresh share left is taken back at the activation, locked or not")
  func staleNotificationIsWithdrawn() async throws {
    await ShareHandoff(center: notifications).announce()
    signedIn.set(false)

    await intake().claimIfNeeded()

    #expect(notifications.waiting.isEmpty)
  }

  @Test("a share that was consumed is not offered again by a later activation")
  func consumedShareIsNotOfferedAgain() async throws {
    try stage()
    let intake = intake()
    await intake.claimIfNeeded()
    _ = await offered()
    store.cancel()

    await intake.claimIfNeeded()
    await intake.claimIfNeeded()

    #expect(!store.isAwaitingTarget)
    #expect(inbox.claim() == nil)
  }

  @Test("a text with a verification link in it is left out of the share, its files stay")
  func verificationLinkTextIsRefused() async throws {
    let link = VerifyLinkCodec.encode(mine: "did:peer:2.EzMine", theirs: "did:peer:2.EzTheirs")
    try stage(text: "verify us: \(link)")

    await intake().claimIfNeeded()

    let content = try #require(await offered())
    #expect(content.text == nil)
    #expect(content.media.count == 1 && content.documents.count == 1)
  }

  @Test("a text-only verification link share says it cannot be shared, offering nothing")
  func verificationLinkOnlyShareSaysSo() async throws {
    let link = VerifyLinkCodec.encode(mine: "did:peer:2.EzMine", theirs: "did:peer:2.EzTheirs")
    try inbox.stage(text: link, files: [])

    await intake().claimIfNeeded()

    #expect(await offered() == nil)
    #expect(qrErrors.messages == [.resource(.shareErrorCannotShare)])
  }

  @Test("a file that cannot be copied is left out, and the rest is offered with a notice")
  func failedCopySaysSo() async throws {
    try stage()
    // The batch goes back with one file the app cannot read, so only its copy fails
    let claimed = try #require(inbox.claim())
    try FileManager.default.setAttributes(
      [.posixPermissions: 0], ofItemAtPath: claimed.items[0].file.path)
    inbox.release(claimed)

    await intake().claimIfNeeded()

    let content = try #require(await offered())
    #expect(content.media.count + content.documents.count == 1)
    #expect(qrErrors.messages == [.resource(.shareErrorSomeNotShared)])
  }

  @Test("a second claim finds nothing and offers nothing new")
  func secondClaimFindsNothing() async throws {
    try stage()
    let intake = intake()
    await intake.claimIfNeeded()
    store.cancel()

    await intake.claimIfNeeded()

    #expect(await offered() == nil)
  }

  @Test("with no signed-in session nothing is taken, and the share stays for later")
  func nothingTakenWhileLocked() async throws {
    try stage()
    signedIn.set(false)
    let intake = intake()

    await intake.claimIfNeeded()
    #expect(await offered() == nil)
    #expect(picks.count == 0)

    signedIn.set(true)
    await intake.claimIfNeeded()
    #expect(await offered() != nil)
  }

  @Test("a lock that comes while the files are copied drops the copies and keeps the share")
  func lockDuringTheClaimKeepsTheShare() async throws {
    try stage()
    await ShareHandoff(center: notifications).announce()
    let calls = ShareTestBox(0)
    let intake = intake(isSignedIn: {
      calls.set(calls.value + 1)
      return calls.value <= 2
    })

    await intake.claimIfNeeded()

    #expect(await offered() == nil)
    #expect(picks.count == 0)
    #expect(notifications.waiting == [ShareHandoff.identifier])

    // The PIN: the share is still there, and is taken now
    await self.intake().claimIfNeeded()
    #expect(notifications.waiting.isEmpty)
    let content = try #require(await offered())
    #expect(content.text == "hi")
    #expect(content.media.count == 1 && content.documents.count == 1)
    #expect(inbox.claim() == nil)
  }

  @Test("a lock that empties the copies while the sign-in still reads true keeps the share too")
  func lockEmptyingTheCopiesKeepsTheShare() async throws {
    try stage()
    let calls = ShareTestBox(0)
    let picks = picks
    let intake = intake(isSignedIn: {
      calls.set(calls.value + 1)
      // The lock's cleanup empties the copies before its teardown flips the sign-in flag
      if calls.value == 3 { picks.empty() }
      return true
    })

    await intake.claimIfNeeded()

    #expect(await offered() == nil)
    #expect(picks.count == 0)

    await self.intake().claimIfNeeded()
    #expect(await offered() != nil)
  }

  @Test("a lock whose teardown has not dropped the sign-in flag yet still keeps the share")
  func lockedSessionTakesNothing() async throws {
    try harness.makeDatabase()
    try stage()
    let container = harness.container
    let authentication = container.authenticationStateManager
    authentication.setSetupCompletedState(true)
    container.keyGate.load(.testKeys())
    defer { container.keyGate.close() }
    try await authentication.onLoginSuccess()
    #expect(authentication.onLocked())
    // No suspension since the lock: the teardown has not run, so the session still reads as
    // authenticated. Whether the claim stops at the lock flag or at the emptied copies, the batch
    // stays for the PIN
    #expect(authentication.isFullyAuthenticated())

    await container.stagedShareIntake.claimIfNeeded()

    #expect(!container.pendingShareStore.isAwaitingTarget)
    #expect(picks.count == 0)
    #expect(try #require(inbox.claim()).items.count == 2)
  }

  @Test("a claim waits for the start's cleanup, which would otherwise empty its copies")
  func waitsForTheStartCleanup() async throws {
    try stage()
    let (gate, release) = AsyncStream.makeStream(of: Void.self)
    let cleanup = StartCleanup()
    cleanup.set(Task { for await _ in gate { break } })
    let intake = intake(startCleanup: cleanup)

    let claim = Task { await intake.claimIfNeeded() }
    await settle()
    #expect(store.isAwaitingTarget == false)

    release.yield()
    await claim.value
    #expect(store.isAwaitingTarget)
  }

  @Test("a text-only share is offered with no files")
  func textOnly() async throws {
    try inbox.stage(text: "just words", files: [])

    await intake().claimIfNeeded()

    let content = try #require(await offered())
    #expect(content == SharedContent(text: "just words"))
  }

  @Test("the extension's caps are the composer's and the blob's")
  func capsAreTheAttachPipelines() {
    #expect(ShareLimits.maxItems == SendAttachmentsUseCase.maxItems)
    #expect(ShareLimits.maxDocumentBytes == NyxBlob.maxPaddedSize)
  }

  @Test("a share that leaves unplaced takes its copies with it")
  func droppedShareTakesItsCopies() async throws {
    try stage()
    await intake().claimIfNeeded()
    let content = try #require(await offered())
    // The container's own store, whose `onDropped` removes the copies
    let container = harness.container
    container.pendingShareStore.offer(content)

    container.pendingShareStore.cancel()

    #expect(picks.count == 0)
  }

  @Test("the app lock drops a waiting share")
  func lockDropsTheShare() async throws {
    let store = PendingShareStore()
    store.offer(SharedContent(text: "x"))

    try PendingShareLockCleanup(store: store).onLocked()

    #expect(!store.isAwaitingTarget)
  }

  @Test("a logout drops the waiting share and what the extension staged")
  func logoutEmptiesTheShare() async throws {
    try stage()
    let container = harness.container
    container.pendingShareStore.offer(SharedContent(text: "x"))
    let transfers = FakeAttachmentTransferRepository()

    try await LogoutEmptyingTransfers(
      transfers: transfers, picks: picks, pendingShare: container.pendingShareStore,
      shareInbox: inbox
    ).stopAtLogout()

    #expect(!container.pendingShareStore.isAwaitingTarget)
    #expect(inbox.claim() == nil)
  }

  @Test("a claim that waits does not hold up the shell's view of the session")
  func claimDoesNotHoldUpTheSessionObserver() async throws {
    // Given a claim parked on the start's cleanup, once the session signs in
    try harness.makeDatabase()
    let container = harness.container
    let (gate, release) = AsyncStream.makeStream(of: Void.self)
    container.startCleanup.set(Task { for await _ in gate { break } })
    let shell = AppShell(container: container)
    shell.start()
    let authentication = container.authenticationStateManager
    authentication.setSetupCompletedState(true)
    container.keyGate.load(.testKeys())
    defer {
      release.finish()
      container.keyGate.close()
    }
    try await authentication.onLoginSuccess()
    #expect(await waitUntil { shell.isAuthenticated })

    // When the app locks while the claim still waits
    #expect(authentication.onLocked())

    // Then the shell sees the lock at once
    #expect(await waitUntil { !shell.isAuthenticated })
  }

  @Test("a start check that failed keeps what the extension staged")
  func failedCheckKeepsTheShare() async throws {
    try stage()
    let shell = AppShell(container: harness.container)

    // The Keychain of the unsigned test host refuses the setup flag, and there is no vault
    shell.start()
    #expect(await waitUntil { shell.navigationViewModel.startDestination == Destinations.welcome })
    await settle()

    #expect(!shell.navigationViewModel.hasNoAccount)
    #expect(inbox.claim() != nil)
  }

  @Test("scenes turning active again and again leave no task behind in the shell")
  func sceneActivationsLeaveNothingBehind() async throws {
    let shell = AppShell(container: harness.container)
    shell.start()
    let before = shell.observerCount

    for _ in 0..<5 { shell.sceneBecameActive() }
    await settle()

    #expect(shell.observerCount == before)
  }

  @Test("the start removes a share nobody took in time from the inbox, before any claim")
  func startPurgesAnExpiredShare() async throws {
    // Staged as of the epoch, which the app's wall clock finds long expired
    let old = ShareInbox(
      baseDirectory: harness.directory.appending(path: "group", directoryHint: .isDirectory),
      clock: ManualClock(wallMillis: 0))
    try old.stage(text: "old", files: [])
    // A claim would delete an expired batch too, so the folder is what shows the start did
    let inboxFolder = harness.directory.appending(
      path: "group/share/inbox", directoryHint: .isDirectory)
    #expect(try FileManager.default.contentsOfDirectory(atPath: inboxFolder.path).count == 1)

    harness.container.emptyLeftoversAtStart()
    await harness.container.startCleanup.finished()

    #expect(try FileManager.default.contentsOfDirectory(atPath: inboxFolder.path).isEmpty)
  }
}

private final class RecordingHandoffCenter: ShareHandoffCenter, @unchecked Sendable {
  private let lock = NSLock()
  private var kept: [String] = []

  var waiting: [String] { lock.withLock { kept } }

  func post(identifier: String, category: String, body: String) async {
    lock.withLock { kept = kept.filter { $0 != identifier } + [identifier] }
  }

  func withdraw(identifier: String) {
    lock.withLock { kept.removeAll { $0 == identifier } }
  }

  func allowsNotifications() async -> Bool { true }
}

/// A value a `@Sendable` closure of a test reads and the test changes.
private final class ShareTestBox<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value

  init(_ value: Value) { stored = value }

  var value: Value { lock.withLock { stored } }

  func set(_ value: Value) { lock.withLock { stored = value } }
}
