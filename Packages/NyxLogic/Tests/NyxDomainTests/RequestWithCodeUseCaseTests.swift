import Foundation
import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// Taking a word code with no screen, which the main device does for a linked device.
struct RequestWithCodeUseCaseTests {
  private static let words = "furnace prefer entire title organ flower miracle someone"
  private static let myDid = "did:peer:2.EzPairwise"
  private static let ownerDid = "did:peer:2.EzCodeOwner"

  private let invites = FakeInviteRepository()
  private let navia = FakeNaviaRepository()
  private let messages = FakeMessageRepository()
  private let deleted = OSAllocatedUnfairLock(initialState: [String]())

  private func useCase() -> RequestWithCodeUseCase {
    navia.stub { $0.generateDID = { _, _ in .success(Self.myDid) } }
    let deleted = deleted
    return RequestWithCodeUseCase(
      wordCode: WordCode(words: Bip39Wordlist.english),
      endpoint: GetMediatorServiceEndpointUseCase(
        mediatorEndpointRepository: FakeMediatorEndpointRepository(endpoint: "https://m.example")),
      generateDid: GeneratePairwiseDidUseCase(naviaRepository: navia),
      mediatorDid: "did:peer:2.EzMediator",
      sendAuth: SendAuthMessageUseCase(inviteRepository: invites),
      take: TakeInviteCodeUseCase(inviteRepository: invites),
      createConversation: CreateConversationUseCase(messageRepository: messages),
      deleteConversation: { id in deleted.withLock { $0.append(id) } },
      sendInvite: SendInviteMessageUseCase(inviteRepository: invites),
      now: { 1_000 }, newId: { "chat-1" })
  }

  private func stubInvites(_ take: CodeTake) {
    invites.stub {
      $0.sendAuthMessage = { _, _ in .success("auth-id") }
      $0.takeInviteCode = { _, _, _ in take }
      $0.sendInviteMessage = { _, _, _, _, _ in .success("invite-id") }
    }
  }

  private var sentInvites: Int {
    invites.calls.filter { if case .sendInviteMessage = $0 { true } else { false } }.count
  }

  private var withdrawn: Bool {
    invites.calls.contains(.withdrawInviteDid(Self.myDid))
  }

  @Test("a code that is taken makes the pending chat and sends the invite")
  func takesAndSends() async {
    stubInvites(
      .taken(
        did: Self.ownerDid, nonce: "n",
        keys: PeerBundle(
          ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
          kem: Data(repeating: 3, count: 1184), caps: 0
        ).inviteKeys(), kem: Data(repeating: 3, count: 1184)))

    let id = await useCase()(Self.words, ownName: "Sara")

    #expect(id == "chat-1")
    #expect(sentInvites == 1)
    #expect(!withdrawn)
    #expect(deleted.withLock { $0 }.isEmpty)
  }

  @Test("a code the mediator refuses sends nothing and gives the DID back")
  func refusedCode() async {
    stubInvites(.invalid)

    let id = await useCase()(Self.words, ownName: "Sara")

    #expect(id == nil)
    #expect(sentInvites == 0)
    #expect(withdrawn)
  }

  @Test("words that are no code do nothing at all")
  func notACode() async {
    stubInvites(.invalid)

    let id = await useCase()("not a code", ownName: "Sara")

    #expect(id == nil)
    #expect(invites.calls.isEmpty)
    #expect(navia.calls.isEmpty)
  }

  @Test("an invite that did not leave removes the chat it made and gives the DID back")
  func inviteFails() async {
    stubInvites(
      .taken(
        did: Self.ownerDid, nonce: "n",
        keys: PeerBundle(
          ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
          kem: Data(repeating: 3, count: 1184), caps: 0
        ).inviteKeys(), kem: Data(repeating: 3, count: 1184)))
    invites.stub { $0.sendInviteMessage = { _, _, _, _, _ in .failure(InviteTestFailure()) } }

    let id = await useCase()(Self.words, ownName: "Sara")

    #expect(id == nil)
    #expect(deleted.withLock { $0 } == ["chat-1"])
    #expect(withdrawn)
  }
}

private struct InviteTestFailure: Error {}
