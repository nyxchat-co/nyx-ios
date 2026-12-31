import NyxData
import NyxTestSupport
import Testing
import os

@testable import NyxAppCore

/// Which link-up of a mailbox is the sweep's and which is the one opening its chat made.
@Suite(.timeLimit(.minutes(1)))
struct MailboxDialMarksTests {
  private static let did = "did:peer:2.EzMailbox"

  private let links = FakeLinks()
  private let marks = MailboxDialMarks()

  private var dialer: MailboxLinksDialer {
    MailboxLinksDialer(
      links: links, directory: { preconditionFailure("no dial reads the directory") },
      closeDue: { false }, marks: marks, report: { _ in nil }, leftAlone: { [] }, askOwed: { [] })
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

private final class FakeLinks: MailboxLinkControl {
  private struct State {
    var up = false
    var comesUp = true
    var awaited = 0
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

  func isUp(_ mailboxDid: String) -> Bool { up }
  func hasRow(_ mailboxDid: String) async -> Bool { true }
  func wake(_ mailboxDid: String) {}
  func awaitUp(_ mailboxDid: String, timeout: Duration) async -> Bool {
    state.withLock {
      $0.awaited += 1
      return $0.comesUp
    }
  }
  func pin(_ mailboxDid: String) {}
  func unpin(_ mailboxDid: String) {}
  func hangUp(_ mailboxDid: String) {}
  func torReady() -> Bool { true }
  func awaitTor() async {}
  func giveUp(_ mailboxDid: String) {}
}
