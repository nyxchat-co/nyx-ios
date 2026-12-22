import Foundation
import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// Taking a scanned invite with no screen, which the main device does for a linked device.
struct RequestWithScanUseCaseTests {
  private static let myDid = "did:peer:2.EzPairwise"
  private static let keys = FakeNaviaRepository.testBundle.inviteKeys()
  private static let qr =
    #"{"did":"did:peer:2.EzOwner","nonce":"9f86d081884c7d659a2feaa0c55ad015","name":"Ana","rk":\#(keys.encoded().compactText)}"#

  private let invites = FakeInviteRepository()
  private let navia = FakeNaviaRepository()
  private let messages = FakeMessageRepository()
  private let verification = FakeContactVerificationRepository()
  private let deleted = OSAllocatedUnfairLock(initialState: [String]())

  private func useCase(validating repository: FakeQrScanRepository = FakeQrScanRepository())
    -> RequestWithScanUseCase
  {
    navia.stub { $0.generateDID = { _, _ in .success(Self.myDid) } }
    let deleted = deleted
    return RequestWithScanUseCase(
      validate: ValidateConnectionCodeUseCase(qrScanRepository: repository),
      endpoint: GetMediatorServiceEndpointUseCase(
        mediatorEndpointRepository: FakeMediatorEndpointRepository(endpoint: "https://m.example")),
      generateDid: GeneratePairwiseDidUseCase(naviaRepository: navia),
      mediatorDid: "did:peer:2.EzMediator",
      sendAuth: SendAuthMessageUseCase(inviteRepository: invites),
      recognise: RecogniseCodeUseCase(verification: verification, inviteRepository: invites),
      prepareVerification: PrepareScanVerificationUseCase(verification: verification),
      take: TakeInviteCodeUseCase(inviteRepository: invites),
      createConversation: CreateConversationUseCase(messageRepository: messages),
      deleteConversation: { id in deleted.withLock { $0.append(id) } },
      sendInvite: SendInviteMessageUseCase(inviteRepository: invites),
      now: { 1_000 }, newId: { "chat-1" })
  }

  private var sentInvites: Int {
    invites.calls.filter { if case .sendInviteMessage = $0 { true } else { false } }.count
  }

  @Test("a scanned invite makes the pending chat and sends the invite")
  func scansAndSends() async {
    invites.stub {
      $0.sendAuthMessage = { _, _ in .success("auth-id") }
      $0.sendInviteMessage = { _, _, _, _, _ in .success("invite-id") }
    }

    #expect(await useCase()(Self.qr, ownName: "Sara") == .sent("chat-1"))
    #expect(sentInvites == 1)
    #expect(
      verification.calls.contains(
        .recordScan(
          conversationId: "chat-1", intake: .link, nonce: "9f86d081884c7d659a2feaa0c55ad015")))
  }

  @Test("a code of a contact this device has a chat with is known, and nothing is sent")
  func knownContact() async throws {
    let set = try #require(KnownTags(bytes: [UInt8](repeating: 1, count: KnownTags.byteCount)))
    invites.stub { $0.fetchKnownTags = { _, _, _ in set } }
    verification.stub {
      $0.recognise = { _, _, _, _ in KnownChat(conversationId: "chat", contactName: "Ana") }
    }

    #expect(await useCase()(Self.qr, ownName: "Sara") == .known)
    #expect(sentInvites == 0)
    #expect(messages.calls.isEmpty)
  }

  @Test("text that is no invite does nothing at all")
  func notAnInvite() async {
    let invalid = FakeQrScanRepository()
    invalid.stub { $0.validateConnectionCode = { _ in .success(false) } }
    #expect(await useCase(validating: invalid)("not an invite", ownName: "Sara") == .invalid)
    #expect(invites.calls.isEmpty)
    #expect(navia.calls.isEmpty)
  }

  @Test("an invite that did not leave removes the chat it made")
  func inviteFails() async {
    invites.stub {
      $0.sendAuthMessage = { _, _ in .success("auth-id") }
      $0.sendInviteMessage = { _, _, _, _, _ in .failure(ScanTestFailure()) }
    }

    #expect(await useCase()(Self.qr, ownName: "Sara") == .failed)
    #expect(deleted.withLock { $0 } == ["chat-1"])
  }
}

private struct ScanTestFailure: Error {}
