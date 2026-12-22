import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import NyxTor
import Testing

@testable import NyxNavia
@testable import NyxWhistle

/// `AccountLinks`, the one wire of the data layer over both owners: a DID is a mailbox, a whistle or
/// neither, and what it sends leaves on the socket of its own link and on no other.
@Suite(.timeLimit(.minutes(1)))
struct AccountLinksTests {
  static let mailbox = "did:peer:2.Ez6LSmailboxOne"
  static let whistle = "did:peer:2.Ez6LSwhistleOne"
  static let other = "did:peer:2.Ez6LSother"
  static let mediator = "did:peer:2.EzMediatorOnion"

  let clock = TestClock()
  let tor = FakeWhistleTor(status: .ready)
  let mailboxSockets = ScriptedSockets()
  let whistleSockets = ScriptedSockets()
  let navia = FakeWhistleNavia()
  let visibility = FakeVisibility(visible: true)
  let links: AccountLinks
  let mailboxes: MailboxLinks

  init() {
    navia.carry(whistle: [Self.whistle], mailbox: [Self.mailbox])
    mailboxSockets.greet(with: ScriptedSockets.hello(box: 21))
    let log = RecordingLogSink().log(.whistles)
    let clocks = ManualClock(wallMillis: 1_000)
    let whistles = WhistleLinks(
      tor: tor, bridges: { TorBridgeChoice() }, sockets: whistleSockets, pow: FakePowSolver(),
      navia: navia,
      deliveries: FakeDeliveries(), visibility: visibility,
      whistles: { FakeWhistleRepository() }, receipts: RecordingDeliveredReceiptQueue(),
      mediatorDID: Self.mediator, clock: clock, wallClock: clocks,
      randomUnit: { 0.5 }, log: log)
    mailboxes = MailboxLinks(
      tor: tor, bridges: { TorBridgeChoice() }, sockets: mailboxSockets, pow: FakePowSolver(),
      navia: navia,
      deliveries: FakeDeliveries(), visibility: visibility,
      registry: { FakeMailboxRegistry(dids: [Self.mailbox]) },
      receipts: RecordingDeliveredReceiptQueue(),
      mediatorDID: Self.mediator, clock: clock, wallClock: clocks,
      randomUnit: { 0.5 }, log: log)
    links = AccountLinks(whistles: whistles, mailboxes: mailboxes)
  }

  @Test(
    "a DID is carried when it is a mailbox or a whistle account, and not otherwise",
    arguments: [(mailbox, true), (whistle, true), (other, false)] as [(String, Bool)])
  func carriesBothKinds(did: String, carried: Bool) async throws {
    #expect(try await links.carries(did) == carried)
  }

  @Test("a send from a mailbox DID leaves on the mailbox's own socket and opens no whistle socket")
  func mailboxSendStaysOnItsLink() async throws {
    links.onSessionOpen()
    mailboxes.wake(Self.mailbox)
    #expect(await waitUntil { mailboxSockets.sockets.first?.sent.count == 1 })
    let socket = mailboxSockets.sockets[0]
    let auth = try JSONObject(parsing: try #require(socket.sent.first))
    socket.push(Self.ack(auth.optString("id"), to: Self.mailbox))
    #expect(await waitUntil { links.isUp(Self.mailbox) })

    let sending = Task {
      try await links.send(
        whistleDid: Self.mailbox, to: Self.other, envelope: #"{"id":"m-1"}"#, openNavia: false)
    }
    #expect(await waitUntil { socket.sent.count == 2 })
    socket.push(Self.ack("m-1", to: Self.mailbox))

    #expect(try await sending.value == .acked)
    #expect(whistleSockets.opened.isEmpty)
    #expect(mailboxSockets.opened.map(\.whistleDid) == [Self.mailbox])
  }

  @Test("a send from a mailbox DID with no link up wakes that link only and says not connected")
  func mailboxSendWakesItsLink() async throws {
    links.onSessionOpen()

    let result = try await links.send(
      whistleDid: Self.mailbox, to: Self.other, envelope: #"{"id":"m-1"}"#, openNavia: false)

    #expect(result == .notConnected)
    #expect(await waitUntil { mailboxSockets.opened.map(\.whistleDid) == [Self.mailbox] })
    #expect(whistleSockets.opened.isEmpty)
    #expect(!navia.calls.contains("packRouted"))
  }

  @Test("a wait for a mailbox DID dials the mailbox's own socket and opens no whistle socket")
  func mailboxWaitDialsItsLink() async throws {
    links.onSessionOpen()

    let waiting = Task { await links.awaitUp(Self.mailbox, timeout: .seconds(60)) }
    #expect(await waitUntil { mailboxSockets.sockets.first?.sent.count == 1 })
    let auth = try JSONObject(parsing: try #require(mailboxSockets.sockets[0].sent.first))
    mailboxSockets.sockets[0].push(Self.ack(auth.optString("id"), to: Self.mailbox))

    #expect(await waiting.value)
    #expect(mailboxSockets.opened.map(\.whistleDid) == [Self.mailbox])
    #expect(whistleSockets.opened.isEmpty)
  }

  static func ack(_ id: String, to did: String) -> String {
    #"{"id":"ack-\#(id)","type":"\#(MediatorPlaintext.typeAck)","from":"\#(mediator)","to":["\#(did)"],"body":{"ids":["\#(id)"]}}"#
  }
}
