import Foundation
import NyxDomain
import NyxNetwork
import NyxPersistence
import NyxProtocol
import Testing

@testable import NyxPay

/// A `fund` frame goes on the socket of the one mailbox its marks belong to, and holds no DID of
/// another mailbox or of the main account.
@Suite(.timeLimit(.minutes(1)))
struct PayMailboxRoutingTests {
  static let epoch = "2026-12"
  static let mailboxA = "did:peer:2.EzMailboxA"
  static let peerA = "did:peer:2.EzPeerOfA"
  static let mailboxB = "did:peer:2.EzMailboxB"
  static let peerB = "did:peer:2.EzPeerOfB"
  static let main = "did:peer:2.EzMainPeer"

  let wallet: PayTestDatabase

  init() async throws {
    wallet = try PayTestDatabase()
    try await wallet.store.savePending(
      PayStore.Pending(epoch: Self.epoch, state: Data(), request: Data()))
    try await wallet.store.completeIssue(
      epoch: Self.epoch, tokens: (1...9).map { payToken(UInt8($0)) })
  }

  private func funder(
    main: ScriptedFundSender, mailboxes: [String: ScriptedFundSender]
  ) -> PayFunder {
    let owners = [
      Self.mailboxA: Self.mailboxA, Self.peerA: Self.mailboxA,
      Self.mailboxB: Self.mailboxB, Self.peerB: Self.mailboxB,
    ]
    return PayFunder(
      store: wallet.store, client: main,
      routing: PayMailboxRouting(
        socket: { did in
          if let owner = owners[did] { return .mailbox(owner) }
          return did == Self.main ? .main : .unknown
        }, client: { mailboxes[$0] ?? ScriptedFundSender([]) }),
      currentEpoch: { PayEpoch(id: Self.epoch)! })
  }

  @Test("the marks of one mailbox's chat go on that mailbox's socket and nowhere else")
  func fundItemsAreASubsetOfTheChatsDids() async {
    let main = ScriptedFundSender([])
    let socketA = ScriptedFundSender([.answers([.ok, .ok])])
    let socketB = ScriptedFundSender([])
    let funder = funder(main: main, mailboxes: [Self.mailboxA: socketA, Self.mailboxB: socketB])

    let result = await funder.fund(
      required: [PayMark(did: Self.peerA, kind: .in)],
      optional: [PayMark(did: Self.mailboxA, kind: .in)])

    #expect(result == .funded)
    #expect(main.sent.isEmpty)
    #expect(socketB.sent.isEmpty)
    #expect(socketA.sent.count == 1)
    #expect(Set(socketA.sent[0].map(\.did)) == [Self.peerA, Self.mailboxA])
  }

  @Test("a frame whose chat is gone is funded on the socket its NACK came on, not on main")
  func theNackSocketWinsOverTheLookup() async {
    let main = ScriptedFundSender([])
    let socketA = ScriptedFundSender([.answers([.ok])])
    let funder = funder(main: main, mailboxes: [Self.mailboxA: socketA])

    let result = await funder.fund(
      required: [PayMark(did: "did:peer:2.EzGonePeer", kind: .in)], optional: [],
      on: .mailbox(Self.mailboxA))

    #expect(result == .funded)
    #expect(main.sent.isEmpty)
    #expect(socketA.sent.count == 1)
  }

  @Test("marks of two mailboxes and of the main account are sent in three frames, one per socket")
  func eachSocketGetsItsOwnMarks() async {
    let main = ScriptedFundSender([.answers([.ok])])
    let socketA = ScriptedFundSender([.answers([.ok])])
    let socketB = ScriptedFundSender([.answers([.ok])])
    let funder = funder(main: main, mailboxes: [Self.mailboxA: socketA, Self.mailboxB: socketB])

    let result = await funder.fund(
      required: [
        PayMark(did: Self.peerA, kind: .in), PayMark(did: Self.peerB, kind: .in),
        PayMark(did: Self.main, kind: .in),
      ], optional: [])

    #expect(result == .funded)
    #expect(main.sent.map { $0.map(\.did) } == [[Self.main]])
    #expect(socketA.sent.map { $0.map(\.did) } == [[Self.peerA]])
    #expect(socketB.sent.map { $0.map(\.did) } == [[Self.peerB]])
  }

  @Test("a new mailbox is funded on its own socket when the wallet has a token")
  func newMailboxIsFundedOnItsOwnSocket() async {
    let main = ScriptedFundSender([])
    let socketA = ScriptedFundSender([.answers([.ok])])
    let funder = funder(main: main, mailboxes: [Self.mailboxA: socketA])

    await PayMailboxFunding(funding: funder).fundNew(mailboxDid: Self.mailboxA)

    #expect(main.sent.isEmpty)
    #expect(socketA.sent.map { $0.map(\.did) } == [[Self.mailboxA]])
  }

  @Test("a renewal puts no fund frame naming a mailbox chat's DID on the main socket")
  func renewalStaysOffTheMainSocket() async throws {
    try await wallet.store.savePending(
      PayStore.Pending(epoch: "2027-01", state: Data(), request: Data()))
    try await wallet.store.completeIssue(
      epoch: "2027-01", tokens: (11...19).map { payToken(UInt8($0)) })
    try await wallet.store.recordFunded(
      [PayMark(did: Self.peerA, kind: .in)], epoch: Self.epoch, on: .mailbox(Self.mailboxA))
    try await wallet.store.recordFunded(
      [PayMark(did: Self.mailboxB, kind: .in)], epoch: Self.epoch, on: .mailbox(Self.mailboxB))
    try await wallet.store.recordFunded(
      [PayMark(did: Self.main, kind: .in)], epoch: Self.epoch, on: .main)
    let main = ScriptedFundSender([.answers([.ok])])
    let socketA = ScriptedFundSender([.answers([.ok])])
    let socketB = ScriptedFundSender([.answers([.ok])])
    let funder = funder(main: main, mailboxes: [Self.mailboxA: socketA, Self.mailboxB: socketB])

    let result = await funder.renew(
      from: PayEpoch(id: Self.epoch)!, to: PayEpoch(id: "2027-01")!,
      mailboxes: [Self.mailboxA, Self.mailboxB])

    #expect(result == .funded)
    #expect(main.sent.flatMap { $0.map(\.did) } == [Self.main])
    #expect(socketA.sent.flatMap { $0.map(\.did) } == [Self.peerA])
    #expect(socketB.sent.flatMap { $0.map(\.did) } == [Self.mailboxB])
  }

  @Test("forgetting a DID drops its marks in every epoch and leaves the others")
  func forgetsADid() async throws {
    let gone = PayMark(did: Self.peerA, kind: .in)
    let kept = PayMark(did: Self.peerB, kind: .in)
    try await wallet.store.recordFunded([gone, kept], epoch: Self.epoch, on: .main)
    try await wallet.store.recordFunded([gone], epoch: "2026-11", on: .main)

    try await wallet.store.forgetFunded(did: Self.peerA)

    #expect(try await wallet.store.fundedMarks(epoch: Self.epoch).map(\.mark) == [kept])
    #expect(try await wallet.store.fundedMarks(epoch: "2026-11").isEmpty)
  }

  @Test("forgetting a mailbox's DID drops the marks put on its socket, whoever they name")
  func forgettingAMailboxDropsItsSocketsMarks() async throws {
    let onA = PayMark(did: Self.peerA, kind: .in)
    let onB = PayMark(did: Self.peerB, kind: .in)
    try await wallet.store.recordFunded([onA], epoch: Self.epoch, on: .mailbox(Self.mailboxA))
    try await wallet.store.recordFunded([onB], epoch: Self.epoch, on: .mailbox(Self.mailboxB))

    try await wallet.store.forgetFunded(did: Self.mailboxA)

    #expect(try await wallet.store.fundedMarks(epoch: Self.epoch).map(\.mark) == [onB])
  }

  @Test("a mark whose DID no socket owns is dropped, not put on the main socket")
  func anUnplaceableMarkGoesNowhere() async throws {
    let main = ScriptedFundSender([.answers([.ok])])
    let funder = funder(main: main, mailboxes: [:])
    let gone = PayMark(did: "did:peer:2.EzDeletedChat", kind: .in)

    let result = await funder.fund(required: [gone], optional: [])

    #expect(result != .funded)
    #expect(main.sent.isEmpty)
    #expect(try await wallet.store.fundedMarks(epoch: Self.epoch).isEmpty)
  }

  @Test("a lookup that fails counts as no socket: nothing goes on the main socket")
  func aFailedLookupGoesNowhere() async throws {
    let main = ScriptedFundSender([.answers([.ok])])
    let funder = PayFunder(
      store: wallet.store, client: main,
      routing: PayMailboxRouting(socket: { _ in .unknown }, client: { _ in main }),
      currentEpoch: { PayEpoch(id: Self.epoch)! })

    _ = await funder.fund(required: [PayMark(did: Self.main, kind: .in)], optional: [])

    #expect(main.sent.isEmpty)
  }

  @Test("a renewal sends a mark where it was put, whatever a lookup says of its chat now")
  func renewalFollowsTheStoredSocket() async throws {
    try await wallet.store.savePending(
      PayStore.Pending(epoch: "2027-01", state: Data(), request: Data()))
    try await wallet.store.completeIssue(
      epoch: "2027-01", tokens: (11...19).map { payToken(UInt8($0)) })
    // peerA's chat is gone: the lookup finds nothing, and so would the old default of main
    try await wallet.store.recordFunded(
      [PayMark(did: "did:peer:2.EzDeletedChat", kind: .in)], epoch: Self.epoch,
      on: .mailbox(Self.mailboxA))
    let main = ScriptedFundSender([.answers([.ok])])
    let socketA = ScriptedFundSender([.answers([.ok])])
    let funder = funder(main: main, mailboxes: [Self.mailboxA: socketA])

    _ = await funder.renew(
      from: PayEpoch(id: Self.epoch)!, to: PayEpoch(id: "2027-01")!, mailboxes: [Self.mailboxA])

    #expect(main.sent.isEmpty)
    #expect(socketA.sent.count == 1)
  }

  @Test("a mailbox that is not up gets no frame, so no link is woken for a renewal")
  func renewalSkipsMailboxesThatAreNotUp() async throws {
    try await wallet.store.recordFunded(
      [PayMark(did: Self.peerA, kind: .in)], epoch: Self.epoch, on: .mailbox(Self.mailboxA))
    let main = ScriptedFundSender([])
    let socketA = ScriptedFundSender([.answers([.ok])])
    let funder = funder(main: main, mailboxes: [Self.mailboxA: socketA])

    _ = await funder.renew(from: PayEpoch(id: Self.epoch)!, to: PayEpoch(id: "2027-01")!)

    #expect(main.sent.isEmpty)
    #expect(socketA.sent.isEmpty)
  }

  @Test("a main socket that cannot take the frame does not hold back a mailbox's renewal")
  func aDownMainSocketLeavesTheMailboxesAlone() async throws {
    try await wallet.store.savePending(
      PayStore.Pending(epoch: "2027-01", state: Data(), request: Data()))
    try await wallet.store.completeIssue(
      epoch: "2027-01", tokens: (11...19).map { payToken(UInt8($0)) })
    try await wallet.store.recordFunded(
      [PayMark(did: Self.main, kind: .in)], epoch: Self.epoch, on: .main)
    try await wallet.store.recordFunded(
      [PayMark(did: Self.peerA, kind: .in)], epoch: Self.epoch, on: .mailbox(Self.mailboxA))
    let main = ScriptedFundSender([.unavailable])
    let socketA = ScriptedFundSender([.answers([.ok])])
    let funder = funder(main: main, mailboxes: [Self.mailboxA: socketA])

    _ = await funder.renew(
      from: PayEpoch(id: Self.epoch)!, to: PayEpoch(id: "2027-01")!, mailboxes: [Self.mailboxA])

    #expect(socketA.sent.count == 1)
    #expect(
      try await wallet.store.isFunded(PayMark(did: Self.peerA, kind: .in), epoch: "2027-01"))
  }

  @Test("the funder forgets the marks of the DIDs it is told to")
  func funderForgetsMarks() async throws {
    let mark = PayMark(did: Self.peerA, kind: .in)
    try await wallet.store.recordFunded([mark], epoch: Self.epoch, on: .mailbox(Self.mailboxA))

    await funder(main: ScriptedFundSender([]), mailboxes: [:]).forgetMarks(of: [Self.peerA])

    #expect(try await wallet.store.fundedMarks(epoch: Self.epoch).isEmpty)
  }
}
