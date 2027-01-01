import Foundation
import NyxAttachments
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import NyxTor
import Testing
import os

@testable import NyxWhistle

/// The turns over the mailbox links themselves, on scripted sockets, so that a link closes and is
/// dialled again as it does; the runner is the fake of `WhistleTransfersTests`.
@Suite(.timeLimit(.minutes(1)))
struct WhistleTransfersLinksTests {
  static let first = MailboxLinksTests.did
  static let second = MailboxLinksTests.didB
  static let dids = ["mail-1": first, "mail-2": second]

  let passes = FakePasses()
  let sockets = ScriptedSockets()
  let linkClock = TestClock()
  let gaps = TestClock()
  let links: MailboxLinks
  let transfers: WhistleTransfers

  init() {
    let sockets = sockets
    sockets.greet(with: ScriptedSockets.hello(box: MailboxLinksTests.box))
    let registry = FakeMailboxRegistry(dids: [Self.first, Self.second])
    let tor = FakeWhistleTor(status: .ready)
    let visibility = FakeVisibility(visible: true)
    let links = MailboxLinks(
      tor: tor, bridges: { TorBridgeChoice() }, sockets: sockets, pow: FakePowSolver(),
      navia: FakeWhistleNavia(), deliveries: FakeDeliveries(), visibility: visibility,
      registry: { registry }, receipts: RecordingDeliveredReceiptQueue(),
      mediatorDID: MailboxLinksTests.mediator, clock: linkClock,
      wallClock: ManualClock(wallMillis: 1_000), randomUnit: { 0.5 },
      log: RecordingLogSink().log(.whistles), maximum: { true })
    self.links = links
    let passes = passes
    transfers = WhistleTransfers(
      runner: { passes }, session: FakeSessionUsable(), visibility: visibility,
      authentications: { links.authentications() }, isUp: { links.isUp($0) },
      awaitUp: { await links.awaitUp($0, timeout: WhistleTransfers.linkWait) },
      awaitUpInTurn: { await links.awaitUpForTurn($0, timeout: WhistleTransfers.linkWait) },
      giveUp: { links.giveUp($0) }, writesNothing: { _ in false },
      thread: { conversationId in
        Self.dids[conversationId].map {
          WhistleThread(whistleDid: $0, organisation: "did:org", isOpen: true, isMailbox: true)
        }
      },
      maximum: { true }, mainSending: { false },
      turns: ChatTurns(clock: gaps, randomUnit: { 0.5 }), tor: tor, clock: TestClock())
    links.onSessionOpen()
  }

  /// Answers the AUTH of the socket at `index` with the mediator's ACK.
  private func acknowledge(_ index: Int) async throws {
    try #require(
      await waitUntil { sockets.sockets.count > index && sockets.sockets[index].sent.count == 1 })
    let auth = try JSONObject(parsing: try #require(sockets.sockets[index].sent.first))
    let id = auth.optString("id")
    sockets.sockets[index].push(
      #"{"id":"ack-\#(id)","type":"\#(MediatorPlaintext.typeAck)","from":"\#(MailboxLinksTests.mediator)","to":["\#(auth.optString("from"))"],"body":{"ids":["\#(id)"],"session":{"nonce":"session-nonce-1","features":[]}}}"#
    )
  }

  @Test("should bring its link up again within the turn, before another chat's account is dialled")
  func closedLinkIsBroughtUpWithinTheTurn() async throws {
    // Given - two mailbox chats, and a first pass under which its link closes
    let sends = OSAllocatedUnfairLock(initialState: [String]())
    let passes = passes
    let sockets = sockets
    let links = links
    passes.script = { conversation, phases in
      guard phases == WhistleTransfers.sendPhases else { return .done }
      let count = sends.withLock {
        $0.append(conversation)
        return $0.filter { $0 == conversation }.count
      }
      if conversation == "mail-1", count == 1 {
        sockets.sockets[0].drop()
        while links.isUp(Self.first) { try await Task.sleep(for: .milliseconds(5)) }
      } else {
        passes.idle.insert(conversation)
      }
      return .done
    }
    passes.working = ["mail-1"]
    transfers.kick(conversationId: "mail-1", for: .queued)
    try #require(await gaps.waitForSleepers(1))
    transfers.kick(conversationId: "mail-2", for: .queued)

    // When - the first turn comes, and its link closes under the pass
    gaps.advance(by: .seconds(30))
    try await acknowledge(0)
    try #require(
      await waitUntil {
        linkClock.advance(by: .seconds(1))
        return sockets.sockets.count == 2
      })

    // Then - the same account again, and the pass goes over the chat once more, with no gap
    try await acknowledge(1)
    try #require(await waitUntil { sends.withLock { $0 } == ["mail-1", "mail-1"] })
    #expect(sockets.opened.map(\.whistleDid) == [Self.first, Self.first])
  }
}
