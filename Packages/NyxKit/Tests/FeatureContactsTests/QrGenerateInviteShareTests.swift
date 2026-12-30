import Foundation
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureContacts

/// The invite link the Generate code tab shares: the port of nyx-android's
/// `QrGenerateInviteShareTest`, under its names where a case has a counterpart.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct QrGenerateInviteShareTests {
  private let qrData =
    #"{"did":"did:peer:2.EzMine","nonce":"9f86d081884c7d659a2feaa0c55ad015","name":"John"}"#
  private let fixture = QrGenerateFixture()

  private func generatedViewModel() async -> QrGenerateViewModel {
    fixture.getUserProfile.stub(.success(QrGenerateFixture.user(displayName: "John")))
    fixture.generateInviteQrCode.stub(
      .success(qrCode: QrGenerateFixture.image, qrData: qrData))
    return await fixture.appearedViewModel()
  }

  @Test("the state keeps the payload and describes itself without it")
  func stateKeepsThePayload() async {
    let state = await generatedViewModel().state

    #expect(state.qrData == qrData)
    #expect(String(describing: state) == "QrGenerateUiState")
    #expect(String(reflecting: state) == "QrGenerateUiState")
  }

  @Test("the share text is the template plus the link")
  func shareTextIsTheTemplatePlusTheLink() {
    let link = InviteLinkCodec.encode(qrData)

    let text = QrGenerateSection.shareText(forLink: link)

    #expect(
      text
        == "Open this link in Nyx to connect with me: \(link)\n\n"
        + "It works once and expires in 24 hours. Don't forward it.")
  }

  @Test(
    "sharing the link marks the code exported first, and the link waits in the state until handled")
  func linkIsMarkedBeforeItLeaves() async {
    let viewModel = await generatedViewModel()

    viewModel.onShareLink()
    await fixture.settle(viewModel)

    #expect(
      fixture.invites.calls == [
        .createInviteCode, .markExported(nonce: "9f86d081884c7d659a2feaa0c55ad015"),
      ])
    let link = viewModel.state.linkToShare
    #expect(link.flatMap(InviteLinkCodec.decode) == qrData)
    #expect(!viewModel.state.isPreparingShare)

    viewModel.onLinkShareHandled()

    #expect(viewModel.state.linkToShare == nil)
  }

  @Test("a code that could not be marked does not leave, and the banner says so")
  func unmarkedCodeDoesNotLeave() async {
    let viewModel = await generatedViewModel()
    fixture.invites.stub { $0.markExported = { _ in false } }

    viewModel.onShareLink()
    await fixture.settle(viewModel)

    #expect(viewModel.state.linkToShare == nil)
    #expect(fixture.qrErrors.messages.count == 1)
    #expect(!viewModel.state.isPreparingShare)
  }

  @Test("a screenshot of the code on screen marks it exported")
  func screenshotMarksTheCode() async {
    let viewModel = await generatedViewModel()

    viewModel.onScreenshotTaken()

    #expect(
      await waitUntil {
        fixture.invites.calls == [
          .createInviteCode, .markExported(nonce: "9f86d081884c7d659a2feaa0c55ad015"),
        ]
      })
  }

  @Test("a screenshot with no code on screen marks nothing")
  func screenshotWithNoCodeMarksNothing() async {
    fixture.socket.connected = false
    let viewModel = fixture.makeViewModel()
    viewModel.onAppear()
    #expect(await fixture.connectionWait.isWaiting())

    viewModel.onScreenshotTaken()
    await Task.yield()

    #expect(fixture.invites.calls.isEmpty)
  }
}
