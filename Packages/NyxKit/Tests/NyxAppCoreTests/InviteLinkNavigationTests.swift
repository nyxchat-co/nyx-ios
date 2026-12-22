import FeatureContacts
import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import NyxTestSupport
import Observation
import Testing
import os

@testable import NyxAppCore

/// What the shell does with a waiting invite link: it asks "Add <name>?" over whatever screen is
/// up, once the user is past onboarding and the PIN, and navigates nowhere.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct InviteLinkShellTests {
  private let qr =
    #"{"did":"did:peer:2.EzScannedContact","nonce":"9f86d081884c7d659a2feaa0c55ad015","name":"Bojana"}"#
  private let clock = ManualClock(wallMillis: 0)
  private let store: PendingInviteStore
  private let shell: AppShell

  /// A shell over a container whose pending-invite store reads the test's clock, started on
  /// `start`: the login screen of a returning user unless a test says otherwise.
  init(start: String = Destinations.login) throws {
    let harness = try ContainerHarness()
    let store = PendingInviteStore(clock: clock)
    _ = harness.container.singles.value("pendingInviteStore") { store }
    self.store = store
    shell = AppShell(container: harness.container)
    shell.router.setStartDestination(start)
    shell.start()
  }

  private var routes: [String] { shell.router.stack?.routes ?? [] }

  private func unlock() async {
    shell.container.navigationHandler.send(ScreenNavigation.loginSucceeded)
    #expect(await waitUntil { routes == [Destinations.home] })
  }

  @Test("a link offered under the lock is asked about at once after the PIN, with no navigation")
  func linkWaitsForThePin() async {
    store.offer(qr)
    #expect(await waitUntil { shell.inviteConfirmation.link != nil })
    #expect(shell.inviteQuestion == nil)

    await unlock()

    #expect(shell.inviteQuestion == LinkConfirm(name: "Bojana"))
    #expect(routes == [Destinations.home])
  }

  @Test("a screen drawn while nothing waited is redrawn when a link comes in")
  func questionRedrawsAScreenDrawnWhileNothingWaited() async {
    await unlock()
    let redrawn = OSAllocatedUnfairLock(initialState: false)
    let drawn = withObservationTracking {
      shell.inviteQuestion
    } onChange: {
      redrawn.withLock { $0 = true }
    }
    #expect(drawn == nil)

    store.offer(qr)

    #expect(await waitUntil { redrawn.withLock { $0 } })
    #expect(shell.inviteQuestion == LinkConfirm(name: "Bojana"))
  }

  @Test("a link offered during onboarding is not asked about")
  func nothingDuringOnboarding() async throws {
    let onboarding = try InviteLinkShellTests(start: Destinations.welcome)

    onboarding.store.offer(onboarding.qr)
    #expect(await waitUntil { onboarding.shell.inviteConfirmation.link != nil })

    #expect(onboarding.shell.inviteQuestion == nil)
  }

  @Test("the same link opened again on another screen is asked about again")
  func reOfferOnAnotherScreen() async {
    await unlock()
    store.offer(qr)
    #expect(await waitUntil { shell.inviteQuestion != nil })
    shell.inviteConfirmation.dismiss()
    #expect(shell.inviteQuestion == nil)

    shell.container.navigationHandler.send(ScreenNavigation.openChat("c1"))
    #expect(await waitUntil { routes.count == 2 })
    store.offer(qr)

    #expect(await waitUntil { shell.inviteQuestion == LinkConfirm(name: "Bojana") })
    #expect(routes == [Destinations.home, Destinations.chatRoute("c1")])
  }

  @Test("cancel forgets the link")
  func cancelForgetsTheLink() async {
    await unlock()
    store.offer(qr)
    #expect(await waitUntil { shell.inviteQuestion != nil })

    shell.inviteConfirmation.dismiss()

    #expect(shell.inviteQuestion == nil)
    #expect(!store.isWaiting)
  }

  @Test("a link that lapsed under the lock is not asked about after the PIN")
  func lapsedLinkIsNotAsked() async {
    store.offer(qr)
    #expect(await waitUntil { shell.inviteConfirmation.link != nil })
    clock.advance(by: PendingInviteStore.timeToLive + .seconds(1))

    await unlock()

    #expect(shell.inviteQuestion == nil)
    #expect(!store.isWaiting)
  }

  @Test("a verification link waits in its own store and shows no sheet under the lock")
  func verificationLinkWaitsInItsOwnStore() async throws {
    let link = VerifyLinkCodec.encode(mine: "did:peer:2.EzMine", theirs: "did:peer:2.EzTheirs")

    shell.inviteLinks.open(link: link)

    let waiting = shell.container.pendingVerifyLinkStore
    var iterator = waiting.awaiting.makeAsyncIterator()
    #expect(await iterator.next() == .some(link))
    #expect(!store.isWaiting)
    await unlock()
    #expect(shell.inviteQuestion == nil)
    // The session is closed again until the PIN opens it, and the sheet reads nothing before that
    let top = try #require(shell.router.stack?.current)
    #expect(shell.verifyLinkViewModel(top) == nil)
  }
}

/// What an invite link opened from outside does at the app's entry: nyx-android's
/// `InviteLinkActivityTest`, which runs the exported activity, becomes the entry that the Universal
/// Link goes through.
@MainActor
struct InviteLinkEntryTests {
  private let qr =
    #"{"did":"did:peer:2.EzScannedContact","nonce":"9f86d081884c7d659a2feaa0c55ad015","name":"Bojana"}"#
  private let store = PendingInviteStore()
  private let qrErrors = RecordingQrErrorProvider()
  private let clock = EntryClock()

  private func entry() -> InviteLinkEntry {
    InviteLinkEntry(
      store: store, verifyLinks: PendingVerifyLinkStore(), qrErrorProvider: qrErrors,
      now: { [clock] in clock.now })
  }

  @Test("a good link offers its code and shows no error")
  func goodLinkOffersItsCode() async {
    entry().open(URL(string: InviteLinkCodec.encode(qr)))

    #expect(await store.waiting == qr)
    #expect(qrErrors.messages.isEmpty)
  }

  @Test("a link opened before onboarding or under the lock waits in memory")
  func linkWaitsInMemory() async {
    let entry = entry()
    entry.open(link: InviteLinkCodec.encode(qr))

    // Nothing consumed it: whoever reads the store later gets it, once
    #expect(await store.waiting == qr)
    #expect(store.claim(expected: qr) == qr)
    #expect(store.claim(expected: qr) == nil)
  }

  @Test("a bad link is refused, says invalid and the store stays empty")
  func badLinkIsRefused() async {
    let entry = entry()
    let bad = [
      "https://evil.example/i#abc",
      "https://\(InviteLinkCodec.inviteHost)/i#%%%",
      "http://\(InviteLinkCodec.inviteHost)/i#abc",
      "",
    ]

    for link in bad {
      entry.open(link: link)
      clock.advance(by: .seconds(5))
    }
    entry.open(link: nil)

    #expect(qrErrors.messages == Array(repeating: .resource(.inviteLinkInvalid), count: 5))
    #expect(await store.waiting == nil)
  }

  @Test("the same link delivered twice at once is one delivery, a repeat later is another")
  func duplicateDelivery() async {
    let entry = entry()
    let bad = URL(string: "https://evil.example/i#abc")

    entry.open(bad)
    entry.open(bad)
    #expect(qrErrors.messages.count == 1)

    clock.advance(by: InviteLinkEntry.duplicateWindow)
    entry.open(bad)
    #expect(qrErrors.messages.count == 2)
  }
}

/// A clock the tests move: the `now` of `InviteLinkEntry`.
@MainActor
final class EntryClock {
  private let start = ContinuousClock.now
  private var elapsed = Duration.zero

  var now: ContinuousClock.Instant { start.advanced(by: elapsed) }

  func advance(by duration: Duration) { elapsed += duration }
}
