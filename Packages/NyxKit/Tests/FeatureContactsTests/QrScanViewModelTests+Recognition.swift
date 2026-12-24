import Foundation
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureContacts
@testable import NyxDomain

/// The recognition of a code before anything is sent (`docs/protocols/whistles.md`, "Contact
/// verification"), and the guard against a camera code that stays in view after its flow.
extension QrScanViewModelTests {
  private static let nonce = "9f86d081884c7d659a2feaa0c55ad015"
  private static let codeDid = "did:peer:2.EzScannedContact"

  /// The set the code's owner published, and a chat of ours it names.
  private func givenARecognisedChat() throws {
    let set = try #require(KnownTags(bytes: [UInt8](repeating: 3, count: KnownTags.byteCount)))
    fixture.invites.stub { $0.fetchKnownTags = { _, _, _ in set } }
    fixture.verification.stub {
      $0.recognise = { _, _, _, _ in KnownChat(conversationId: "chat-1", contactName: "Sara") }
    }
  }

  private func scan(intake: ScanIntake = .camera) async -> QrScanViewModel {
    fixture.stubScanReady()
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub { $0.sendAuthMessage = { _, _ in .success("auth-id") } }
    let viewModel = await fixture.appearedViewModel()
    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: intake)
    await fixture.settle(viewModel)
    return viewModel
  }

  @Test("a code the set names ends the flow before anything is sent, and gives its DID up")
  func matchEndsTheFlow() async throws {
    try givenARecognisedChat()

    let viewModel = await scan()

    #expect(
      fixture.invites.calls.contains(
        .fetchKnownTags(
          codeDid: Self.codeDid, nonce: Self.nonce, via: QrScanFixture.myPairwiseDid)))
    #expect(
      !fixture.invites.calls.contains(
        .sendAuthMessage(myDid: QrScanFixture.myPairwiseDid, contactDid: Self.codeDid)))
    #expect(fixture.sentInvites.isEmpty)
    #expect(fixture.createdConversations.isEmpty)
    #expect(!viewModel.state.showInviteModal)
    #expect(viewModel.state.scannedQrData == nil)
    #expect(viewModel.state.error == nil)
    #expect(fixture.discards.withLock { $0 } == [QrScanFixture.myPairwiseDid])
    #expect(fixture.recognised.withLock { $0.map { [$0.0, $0.1] } } == [["chat-1", "Sara"]])
  }

  @Test(
    "only a camera scan offers 'verified in person'",
    arguments: [(ScanIntake.camera, true), (.link, false)])
  func onlyTheCameraOffersVerification(intake: ScanIntake, offered: Bool) async throws {
    try givenARecognisedChat()

    _ = await scan(intake: intake)

    #expect(fixture.recognised.withLock { $0.last?.2 } == offered)
  }

  @Test("the tap on 'verified in person' marks the chat and queues the proof")
  func tapVerifies() async throws {
    try givenARecognisedChat()
    _ = await scan()

    await fixture.verifyInPerson.withLock { $0 }?()

    #expect(
      fixture.verification.calls.contains(
        .confirmInPerson(conversationId: "chat-1", codeDid: Self.codeDid, nonce: Self.nonce)))
  }

  @Test("a set that cannot be read, or names no chat, gives the invite modal")
  func noMatchGivesTheInviteModal() async {
    let viewModel = await fixture.scanThroughAuth()

    #expect(viewModel.state.showInviteModal)
    #expect(fixture.recognised.withLock { $0.isEmpty })
    #expect(fixture.discards.withLock { $0.isEmpty })
  }

  @Test("a camera code still in view is not taken again until the camera stops reading it")
  func codeStillInViewIsNotTakenAgain() async {
    let viewModel = await fixture.scanThroughAuth()
    #expect(viewModel.state.showInviteModal)
    viewModel.onInviteModalDismissed()
    // the modal stayed up past the cooldown, as the person took their time
    fixture.wallClock.advance(by: .seconds(30))
    viewModel.resumeScanning()
    await fixture.settle(viewModel)

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(fixture.generatedDids.count == 1)
    #expect(fixture.validateConnectionCode.calls == [QrScanFixture.scannedQr])

    // it is let through once the camera has not read it for the cooldown
    fixture.wallClock.advance(by: .milliseconds(viewModel.state.scanCooldownMs))
    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(fixture.generatedDids.count == 2)
  }
}
