import Foundation
import NyxDomain
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxPay

@Suite(.timeLimit(.minutes(1)))
struct PayFunderTests {
  static let epoch = "2026-12"
  static let mark = PayMark(did: "did:peer:2.EzPeer", kind: .in)
  static let other = PayMark(did: "did:peer:2.EzOwn", kind: .in)

  let wallet: PayTestDatabase

  init() async throws {
    wallet = try PayTestDatabase()
    try await wallet.store.savePending(
      PayStore.Pending(epoch: Self.epoch, state: Data(), request: Data()))
    try await wallet.store.completeIssue(
      epoch: Self.epoch, tokens: [payToken(1), payToken(2), payToken(3)])
  }

  private func funder(_ replies: [PayFundClient.Reply]) -> (PayFunder, ScriptedFundSender) {
    let sender = ScriptedFundSender(replies)
    let funder = PayFunder(
      store: wallet.store, client: sender, currentEpoch: { PayEpoch(id: Self.epoch)! })
    return (funder, sender)
  }

  @Test("an ok answer burns the token, and a NACK later funds the mark again")
  func okBurnsAndANackFundsAgain() async throws {
    let (funder, sender) = funder([.answers([.ok]), .answers([.ok])])

    #expect(await funder.fund([Self.mark]) == .funded)
    #expect(try await wallet.store.isFunded(Self.mark, epoch: Self.epoch))
    #expect(await funder.fund([Self.mark]) == .funded)

    #expect(sender.sent.count == 2)
    #expect(try await wallet.store.freshCount(epoch: Self.epoch) == 1)
  }

  @Test("an already answer keeps the token")
  func alreadyKeepsToken() async throws {
    let (funder, _) = funder([.answers([.already])])

    #expect(await funder.fund([Self.mark]) == .funded)
    #expect(try await wallet.store.freshCount(epoch: Self.epoch) == 3)
  }

  @Test("an invalid token is burnt and the next one is tried")
  func invalidTriesNext() async throws {
    let (funder, sender) = funder([.answers([.invalid]), .answers([.ok])])

    #expect(await funder.fund([Self.mark]) == .funded)

    #expect(sender.sent.count == 2)
    #expect(sender.sent[0][0].token != sender.sent[1][0].token)
    #expect(try await wallet.store.freshCount(epoch: Self.epoch) == 1)
  }

  @Test("a frame with no answer sent again finds its token spent, and the mark stands")
  func lostAnswerThenSpent() async throws {
    let (funder, sender) = funder([.unanswered, .answers([.spent])])

    #expect(await funder.fund([Self.mark]) == .unavailable)
    #expect(await funder.fund([Self.mark]) == .funded)

    #expect(sender.sent[0][0].token == sender.sent[1][0].token)
    #expect(try await wallet.store.freshCount(epoch: Self.epoch) == 2)
  }

  @Test("a spent token that was not lost with a frame is replaced")
  func spentIsReplaced() async throws {
    let (funder, sender) = funder([.answers([.spent]), .answers([.ok])])

    #expect(await funder.fund([Self.mark]) == .funded)
    #expect(sender.sent[0][0].token != sender.sent[1][0].token)
  }

  @Test("an empty wallet has no token to fund with")
  func emptyWallet() async throws {
    try await wallet.store.markSpent(
      ids: try await wallet.store.freshTokens(epoch: Self.epoch, limit: 9).map(\.id))
    let (funder, sender) = funder([])

    #expect(await funder.fund([Self.mark]) == .noToken)
    #expect(sender.sent.isEmpty)
  }

  @Test("two marks go in one frame, each with a token of its own")
  func twoMarksOneFrame() async throws {
    let (funder, sender) = funder([.answers([.ok, .ok])])

    #expect(await funder.fund([Self.mark, Self.other, Self.mark]) == .funded)

    #expect(sender.sent.count == 1)
    #expect(sender.sent[0].map(\.did) == [Self.mark.did, Self.other.did])
    #expect(Set(sender.sent[0].map(\.token)).count == 2)
  }

  @Test("a rate limit or a refused frame ends the request and keeps the tokens")
  func unavailableKeepsTokens() async throws {
    let (funder, _) = funder([.rateLimited])

    #expect(await funder.fund([Self.mark]) == .unavailable)
    #expect(try await wallet.store.freshCount(epoch: Self.epoch) == 3)
  }

  @Test("two requests at once never take the same token")
  func concurrentRequestsTakeOwnTokens() async throws {
    let (funder, sender) = funder([.answers([.ok]), .answers([.ok])])

    async let first = funder.fund([Self.mark])
    async let second = funder.fund([Self.other])
    let results = await [first, second]

    #expect(results == [.funded, .funded])
    #expect(sender.sent.count == 2)
    #expect(sender.sent[0][0].token != sender.sent[1][0].token)
  }

  @Test("an optional mark without a token does not spoil a request whose required mark stands")
  func optionalMarkWithoutToken() async throws {
    try await wallet.store.markSpent(
      ids: try await wallet.store.freshTokens(epoch: Self.epoch, limit: 2).map(\.id))
    let (funder, sender) = funder([.answers([.ok])])

    #expect(await funder.fund(required: [Self.mark], optional: [Self.other]) == .funded)
    #expect(sender.sent.count == 1)
    #expect(sender.sent[0].map(\.did) == [Self.mark.did])
  }

  @Test("a required mark with no token left is no token, whatever the optional ones got")
  func requiredWithoutToken() async throws {
    try await wallet.store.markSpent(
      ids: try await wallet.store.freshTokens(epoch: Self.epoch, limit: 3).map(\.id))
    let (funder, _) = funder([])

    #expect(await funder.fund(required: [Self.mark], optional: [Self.other]) == .noToken)
  }

  @Test("a token that stays reserved after an unanswered frame is not given to another mark")
  func reservationHolds() async throws {
    let (funder, sender) = funder([.unanswered, .answers([.ok])])

    #expect(await funder.fund([Self.mark]) == .unavailable)
    #expect(await funder.fund([Self.other]) == .funded)

    #expect(sender.sent[0][0].token != sender.sent[1][0].token)
  }

  @Test("an open invite costs one token a month, and its mark renews only once it is a chat")
  func openInvites() async throws {
    let next = "2027-01"
    try await wallet.store.savePending(
      PayStore.Pending(epoch: next, state: Data(), request: Data()))
    try await wallet.store.completeIssue(epoch: next, tokens: [payToken(11), payToken(12)])
    let (funder, sender) = funder([.answers([.ok, .ok]), .answers([.ok])])
    let newYear = PayEpoch(id: next)!.startMillis
    let invites = [
      OpenInvite(did: Self.mark.did, until: newYear - 1),
      OpenInvite(did: Self.other.did, until: newYear),
    ]

    await funder.fundInvites(invites)
    await funder.fundInvites(invites)

    #expect(
      sender.sent.map { $0.map(\.did) } == [[Self.mark.did, Self.other.did], [Self.other.did]])
    #expect(try await wallet.store.freshCount(epoch: Self.epoch) == 1)
    #expect(try await wallet.store.fundedMarks(epoch: Self.epoch).isEmpty)
    #expect(try await wallet.store.markedDidCount(epoch: Self.epoch) == 0)

    await funder.keepInviteMark(of: Self.mark.did)
    #expect(try await wallet.store.fundedMarks(epoch: Self.epoch).map(\.mark) == [Self.mark])
  }

  @Test("after a batch only an invite made just now is marked at once")
  func inviteOnTheScreen() async throws {
    let now = Int64(1_796_860_800_000)
    let hold = PayMarkHold(preferences: InMemoryAutoDownloadPreferences(), nowMillis: { now })
    hold.start { $0.lowerBound }
    let sender = ScriptedFundSender([.answers([.ok])])
    let funder = PayFunder(
      store: wallet.store, client: sender, currentEpoch: { PayEpoch(id: Self.epoch)! }, hold: hold)
    let old = OpenInvite(
      did: Self.mark.did, until: now + 1, made: now - PayFunder.inviteShown)

    await funder.fundInvites([old])
    #expect(sender.sent.isEmpty)
    await funder.fundInvites([old, OpenInvite(did: Self.other.did, until: now + 1, made: now)])

    #expect(sender.sent.map { $0.map(\.did) } == [[Self.other.did]])
  }

  @Test("invites leave the last quarter of the tokens to the chats, the newest invite first")
  func invitesLeaveTokens() async throws {
    try await wallet.store.addTokens(epoch: Self.epoch, tokens: (4...8).map { payToken($0) })
    let (funder, sender) = funder([.answers(Array(repeating: .ok, count: 6))])

    await funder.fundInvites((1...9).map { OpenInvite(did: "did:peer:2.Ez\($0)", until: .max) })

    #expect(sender.sent.map { $0.map(\.did) } == [(4...9).map { "did:peer:2.Ez\($0)" }])
    #expect(try await wallet.store.freshCount(epoch: Self.epoch) == 2)
  }

  @Test(
    "a token written to one link is never written to another, whatever was answered",
    arguments: [
      PayFundClient.Reply.answers([.ok]), .answers([.already]), .answers([.spent]),
      .answers([.invalid]), .answers([.gone]), .rateLimited, .unanswered,
    ])
  func tokenStaysOnItsLink(reply: PayFundClient.Reply) async throws {
    try await wallet.store.addTokens(epoch: Self.epoch, tokens: (10..<60).map { payToken($0) })
    let main = ScriptedFundSender(Array(repeating: reply, count: 50))
    let boxes = [
      "box-1": ScriptedFundSender(Array(repeating: reply, count: 50)),
      "box-2": ScriptedFundSender(Array(repeating: reply, count: 50)),
    ]
    // A new funder for each, as after a restart; the chat of "peer" moves from the main socket to
    // the first mailbox
    for (socket, peer) in [
      (MarkSocket.main, "peer"), (.mailbox("box-1"), "peer"), (.mailbox("box-2"), "peer-2"),
      (.main, "peer-3"), (.mailbox("box-1"), "peer-4"),
    ] {
      let funder = PayFunder(
        store: wallet.store, client: main,
        routing: PayMailboxRouting(socket: { _ in .unknown }, client: { boxes[$0]! }),
        currentEpoch: { PayEpoch(id: Self.epoch)! })
      _ = await funder.fund(
        required: [PayMark(did: peer, kind: .in)], optional: [], on: socket)
    }

    let seen = [main, boxes["box-1"]!, boxes["box-2"]!].map { Set($0.sent.joined().map(\.token)) }
    #expect(seen.allSatisfy { !$0.isEmpty })
    #expect(seen[0].isDisjoint(with: seen[1]))
    #expect(seen[0].isDisjoint(with: seen[2]))
    #expect(seen[1].isDisjoint(with: seen[2]))
  }
}
