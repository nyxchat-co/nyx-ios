import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxSecurity
import NyxTestSupport
import NyxWake
import Testing
import os

@testable import NyxAppCore
@testable import NyxData

/// Which link-up of a mailbox is the sweep's and which is the one opening its chat made.
@Suite(.timeLimit(.minutes(1)))
struct MailboxDialMarksTests {
  private static let did = "did:peer:2.EzMailbox"

  private let links = FakeLinks()
  private let marks = MailboxDialMarks()

  private var dialer: MailboxLinksDialer {
    MailboxLinksDialer(
      links: links, directory: { preconditionFailure("no dial reads the directory") },
      closeDue: { false }, marks: marks, report: { _ in nil }, leftAlone: { [] }, askOwed: { [] },
      awaitingLinkUp: { [] }, transferring: { [] })
  }

  /// What the work of one link-up sees itself as.
  private func linkUp() async -> (swept: Bool, opened: Bool) {
    let seen = OSAllocatedUnfairLock(initialState: (swept: false, opened: false))
    await marks.linkUp(of: Self.did) { _ in
      let now = (swept: SweptLinkUp.active, opened: OpenedLinkUp.active)
      seen.withLock { $0 = now }
    }.value
    return seen.withLock { $0 }
  }

  @Test("the sweep's dial marks the one link-up that answers it")
  func sweptOnce() async {
    #expect(await dialer.dialForSweep(Self.did))

    #expect(await linkUp() == (swept: true, opened: false))
    #expect(await linkUp() == (swept: false, opened: false))
  }

  @Test("no link-up is the sweep's after a link that was up, a dial that failed, or another dial")
  func notSwept() async {
    links.up = true
    #expect(await dialer.dialForSweep(Self.did))
    #expect(!(await linkUp().swept))
    links.up = false

    links.comesUp = false
    #expect(!(await dialer.dialForSweep(Self.did)))
    #expect(!(await linkUp().swept))
    links.comesUp = true

    #expect(await dialer.dialForSweep(Self.did))
    #expect(await dialer.dial(Self.did))
    #expect(!(await linkUp().swept))

    #expect(await dialer.dialForSweep(Self.did))
    await dialer.woken([Self.did])
    #expect(!(await linkUp().swept))
  }

  @Test("opening a chat marks the link-up its own dial brings, once")
  func openedOnce() async {
    marks.openChat(Self.did, links: links)
    #expect(await dialer.dial(Self.did))

    #expect(await linkUp() == (swept: false, opened: true))
    #expect(await linkUp() == (swept: false, opened: false))
  }

  @Test("a chat on screen marks nothing where its link was up, woken, closed or locked away")
  func notOpened() async {
    links.up = true
    marks.openChat(Self.did, links: links)
    #expect(!(await linkUp().opened))
    links.up = false

    marks.openChat(Self.did, links: links)
    await dialer.woken([Self.did])
    #expect(!(await linkUp().opened))

    marks.openChat(Self.did, links: links)
    marks.closeChat(Self.did, links: links)
    #expect(!(await linkUp().opened))

    marks.openChat(Self.did, links: links)
    marks.reset()
    #expect(!(await linkUp().opened))
  }

  @Test("a dial of an opened chat that does not come up leaves no mark for a later link-up")
  func openedDialFails() async {
    links.comesUp = false
    marks.openChat(Self.did, links: links)

    #expect(await waitUntil { links.awaited > 0 })
    for _ in 0..<100 { await Task.yield() }

    #expect(!(await linkUp().opened))
  }
}

/// The scheduler, its dialer, the marks and the wait of a new mailbox together, over a link that
/// stays up once it is dialled.
@Suite(.timeLimit(.minutes(1)))
struct MailboxFirstWriteDialTests {
  private static let did = "did:peer:2.EzMailbox"
  private static let hour: Int64 = 60 * 60 * 1_000

  /// What keeps the sweep off the mailbox for a turn.
  enum Engaged: CaseIterable, Sendable {
    case nothing, call, transfer
  }

  @Test(
    "a new mailbox whose chat stays on screen through its whole wait is hung up and dialled by the sweep, after a call or a transfer on it",
    arguments: Engaged.allCases)
  func pinnedThroughTheWait(engaged: Engaged) async throws {
    let folder = TemporaryFolder("MailboxFirstWrite")
    let store = DeviceStore(
      database: try NyxDatabase.open(
        passphraseProvider: FakeDatabasePassphraseProvider(
          passphrase: [UInt8](repeating: 3, count: 32)),
        directory: folder.url))
    let clock = ManualClock(wallMillis: 1_800_000_000_000)
    let waits = FirstWriteWait(
      store: store, isolated: AllIsolated(), clock: clock, draw: { $0.lowerBound })
    try await waits.begin([Self.did])
    let links = FakeLinks()
    let marks = MailboxDialMarks()
    // As the container does at each authentication of the link
    links.onUp = { did in
      await marks.linkUp(of: did) { did in
        await MailboxReach.$current.withValue(MailboxReach(mailbox: did)) {
          _ = await waits.holds(did)
        }
      }.value
    }
    let transferring = OSAllocatedUnfairLock(initialState: Set<String>())
    let scheduler = MailboxScheduler(
      dialer: MailboxLinksDialer(
        links: links, directory: { OneMailbox(did: Self.did, clock: clock) },
        closeDue: { false }, marks: marks, report: { _ in nil }, leftAlone: { [] },
        askOwed: { await waits.owed() }, awaitingLinkUp: { await waits.awaitingLinkUp() },
        transferring: { transferring.withLock { $0 } }),
      now: { clock.currentTimeMillis })

    marks.openChat(Self.did, links: links)
    await scheduler.pin(Self.did)
    #expect(await waits.holds(Self.did))

    clock.advance(by: .milliseconds(Int(2 * Self.hour)))
    await waits.release()
    links.callHeld = engaged == .call
    transferring.withLock { $0 = engaged == .transfer ? [Self.did] : [] }

    if engaged != .nothing {
      #expect(await scheduler.sweepOnce() == nil)
      #expect(links.hangUps == 0)
      #expect(await waits.holds(Self.did))
      links.callHeld = false
      transferring.withLock { $0 = [] }
    }
    #expect(await scheduler.sweepOnce() == Self.did)

    #expect(links.hangUps == 1)
    #expect(!(await waits.holds(Self.did)))
    // The session with our root is noted as asked, or not: either way no second hang-up
    #expect(await scheduler.sweepOnce() == nil)
    #expect(links.hangUps == 1)
  }
}

private struct AllIsolated: IsolatedMailboxes {
  func isIsolated(_ ourDid: String) async -> Bool { true }
  func isolatedDid(ofConversation conversationId: String) async throws -> String? { nil }
}

/// A directory of one mailbox, which authenticated a moment ago.
private struct OneMailbox: MailboxDirectory {
  let did: String
  let clock: ManualClock

  func mailboxConversationIds() -> AsyncStream<Set<String>> { AsyncStream { $0.finish() } }
  func progress() -> AsyncStream<MailboxMigrationProgress> { AsyncStream { $0.finish() } }
  func activities() async throws -> [MailboxActivityRow] {
    [MailboxActivityRow(did: did, lastAuthAtMs: clock.currentTimeMillis)]
  }
  func wakeKeyOwners() async throws -> [(wakeKey: Data, did: String)] { [] }
  func mailboxDid(conversationId: String) async throws -> String? { nil }
  func socket(ofMarkOn did: String) async throws -> MarkSocket { .main }
}

private final class FakeLinks: MailboxLinkControl {
  private struct State {
    var up = false
    var comesUp = true
    var awaited = 0
    var hangUps = 0
    var callHeld = false
    var onUp: (@Sendable (String) async -> Void)?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var up: Bool {
    get { state.withLock { $0.up } }
    set { state.withLock { $0.up = newValue } }
  }
  var comesUp: Bool {
    get { state.withLock { $0.comesUp } }
    set { state.withLock { $0.comesUp = newValue } }
  }
  var awaited: Int { state.withLock { $0.awaited } }
  var hangUps: Int { state.withLock { $0.hangUps } }
  var callHeld: Bool {
    get { state.withLock { $0.callHeld } }
    set { state.withLock { $0.callHeld = newValue } }
  }
  /// What an authentication runs. With one set, a dial that comes up leaves the link up.
  var onUp: (@Sendable (String) async -> Void)? {
    get { state.withLock { $0.onUp } }
    set { state.withLock { $0.onUp = newValue } }
  }

  func isUp(_ mailboxDid: String) -> Bool { up }
  func hasRow(_ mailboxDid: String) async -> Bool { true }
  func wake(_ mailboxDid: String) {}
  func awaitUp(_ mailboxDid: String, timeout: Duration) async -> Bool {
    let (comesUp, authenticated) = state.withLock {
      $0.awaited += 1
      let authenticated = $0.comesUp && !$0.up ? $0.onUp : nil
      if authenticated != nil { $0.up = true }
      return ($0.comesUp, authenticated)
    }
    await authenticated?(mailboxDid)
    return comesUp
  }
  func pin(_ mailboxDid: String) {}
  func unpin(_ mailboxDid: String) {}
  func hangUp(_ mailboxDid: String) {
    state.withLock {
      $0.hangUps += 1
      $0.up = false
    }
  }
  func isHeldForCall(_ mailboxDid: String) -> Bool { callHeld }
  func torReady() -> Bool { true }
  func awaitTor() async {}
  func giveUp(_ mailboxDid: String) {}
}
