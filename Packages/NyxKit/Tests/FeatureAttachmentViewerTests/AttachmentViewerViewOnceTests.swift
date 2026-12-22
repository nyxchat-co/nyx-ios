import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureAttachmentViewer

/// The viewer on a view-once item: it is hidden until the one look is granted, a second look is
/// refused, nothing leaves it, and the item is consumed when the look ends. The view-once cases of
/// Android's viewer view model test, with the ones iOS adds for a refused or failed look.
@MainActor
@Suite(.timeLimit(.minutes(1)))
final class AttachmentViewerViewOnceTests {
  private typealias Fixture = AttachmentViewerFixture

  private let fixture = AttachmentViewerFixture()

  private func viewOnceMessage(senderId: String = Fixture.peerDid, viewed: Bool = false)
    -> Message
  {
    Message(
      id: "message-1", conversationId: Fixture.conversationId, senderId: senderId, content: "",
      timestamp: 1_000, status: .delivered, type: .image,
      attachments: [Fixture.attachment(.image, .available)], viewOnce: true,
      viewedAt: viewed ? 5 : nil)
  }

  private func shown() async -> AttachmentViewerViewModel {
    let viewModel = fixture.makeViewModel()
    viewModel.onAppear()
    #expect(await waitUntil { !viewModel.state.isLoading })
    return viewModel
  }

  @Test("should take the look before it shows the item, and show it once granted")
  func lookGranted() async {
    fixture.givenConversation([viewOnceMessage()])

    let viewModel = await shown()

    #expect(fixture.openViewOnce.calls == ["message-1"])
    #expect(viewModel.state.viewOnce)
    #expect(viewModel.state.item?.id == Fixture.attachmentId)
  }

  @Test("should show nothing when the look is refused")
  func lookRefused() async {
    fixture.openViewOnce.stub(false)
    fixture.givenConversation([viewOnceMessage(viewed: true)])

    let viewModel = await shown()

    #expect(viewModel.state.item == nil)
    #expect(viewModel.state.items.isEmpty)
    #expect(viewModel.state.viewOnce)
  }

  @Test("should show nothing when the look cannot be taken")
  func lookFails() async {
    fixture.openViewOnce.stub(throwing: TestFailure("disk"))
    fixture.givenConversation([viewOnceMessage()])

    let viewModel = await shown()

    #expect(viewModel.state.item == nil)
  }

  @Test("should ask for the look once, however often the message changes")
  func askedOnce() async {
    fixture.givenConversation([viewOnceMessage()])
    let viewModel = await shown()

    fixture.messages.value = [viewOnceMessage(viewed: true)]
    #expect(await waitUntil { fixture.openViewOnce.calls.count >= 1 })

    #expect(fixture.openViewOnce.calls.count == 1)
    #expect(viewModel.state.item != nil)
  }

  @Test("should not treat our own view-once message, or an ordinary one, as a look")
  func ownAndOrdinary() async {
    fixture.givenConversation([viewOnceMessage(senderId: Fixture.ownDid)])
    let own = await shown()
    #expect(!own.state.viewOnce)
    #expect(fixture.openViewOnce.calls.isEmpty)
  }

  @Test("should offer no export of a view-once item")
  func noExport() async {
    fixture.givenConversation([viewOnceMessage()])
    let viewModel = await shown()

    viewModel.onShare()
    viewModel.onSave()
    viewModel.onForwardClick()
    viewModel.onMenuClick()
    viewModel.onMoreReactionsClick()

    #expect(viewModel.state.item?.actions.contains(.export) != true)
    #expect(fixture.exportAttachment.calls.isEmpty)
    #expect(viewModel.state.message?.canForward == false)
    #expect(viewModel.state.message?.canReact == false)
    #expect(viewModel.state.sheet == nil)
    #expect(fixture.chatRequests.pending == nil)
  }

  @Test("should offer no export of our own view-once item either")
  func noExportOfOwn() async {
    fixture.givenConversation([viewOnceMessage(senderId: Fixture.ownDid)])
    let viewModel = await shown()

    viewModel.onShare()
    viewModel.onSave()

    #expect(viewModel.state.item?.actions.contains(.export) != true)
    #expect(fixture.exportAttachment.calls.isEmpty)
  }

  @Test("should consume the item when the screen is cleared after the look")
  func consumeOnClear() async {
    fixture.givenConversation([viewOnceMessage()])
    let viewModel = await shown()

    viewModel.onCleared()

    #expect(await waitUntil { fixture.consumeViewOnce.calls == ["message-1"] })
  }

  @Test("should consume the item once, however often the screen leaves")
  func consumeOnce() async {
    fixture.givenConversation([viewOnceMessage()])
    let viewModel = await shown()

    viewModel.onCleared()
    viewModel.onCleared()

    #expect(await waitUntil { fixture.consumeViewOnce.calls.count >= 1 })
    #expect(fixture.consumeViewOnce.calls.count == 1)
  }

  @Test("should consume nothing when the look was refused")
  func consumeNothingWhenRefused() async {
    fixture.openViewOnce.stub(false)
    fixture.givenConversation([viewOnceMessage(viewed: true)])
    let viewModel = await shown()

    viewModel.onCleared()
    viewModel.onStopped()

    #expect(fixture.consumeViewOnce.calls.isEmpty)
  }

  @Test("should end the look and close the screen when the viewer leaves the foreground")
  func stoppedEndsTheLook() async {
    fixture.givenConversation([viewOnceMessage()])
    let viewModel = await shown()
    let events = StreamLog(viewModel.events)

    viewModel.onStopped()

    #expect(await events.waitFor(count: 1))
    #expect(events.elements == [.navigateBack])
    #expect(await waitUntil { fixture.consumeViewOnce.calls == ["message-1"] })
  }

  @Test("should leave an ordinary item alone when the viewer is stopped")
  func stoppedLeavesOrdinaryItems() async {
    fixture.givenConversation([Fixture.message(Fixture.attachment(.image, .available))])
    let viewModel = await shown()

    viewModel.onStopped()
    viewModel.onCleared()

    #expect(fixture.consumeViewOnce.calls.isEmpty)
  }
}
