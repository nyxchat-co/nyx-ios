import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// The tests of `ChatViewModelAttachmentsTests` on shared into the chat; send; the sheet
/// and the camera going (iOS-only); fixtures.
extension ChatViewModelAttachmentsTests {
  // MARK: Shared into the chat

  @Test(
    "should put shared text in the draft and shared media and files through the pick pipeline, sending nothing"
  )
  func sharedInGoesThroughThePickPipeline() async {
    // Given
    let vm = await fixture.directViewModel()
    fixture.classifyEveryPickAsFile()
    fixture.classifyPickedAttachments.stub(answer: { params in
      ClassifiedPicks(
        items: params.uris.map {
          ClassifiedPick(
            item: OutgoingAttachment(
              sourceUri: $0, kind: params.fromPhotoPicker ? .image : .file),
            displayName: nil, size: nil)
        },
        tooLarge: [])
    })

    // When
    vm.onSharedIn(
      SharedContent(
        media: [TestSources.photo], documents: [TestSources.document], text: "look at this"))
    #expect(await settle(vm))

    // Then each door is asked once, the selection holds both, and nothing is sent. The two reads
    // run as two jobs, as Android's two launches do, so which one lands first is not pinned
    let calls = fixture.classifyPickedAttachments.calls
    #expect(calls.count == 2)
    #expect(
      calls.contains(
        ClassifyPickedAttachmentsParams(uris: [TestSources.photo], fromPhotoPicker: true)))
    #expect(
      calls.contains(
        ClassifyPickedAttachmentsParams(uris: [TestSources.document], fromPhotoPicker: false)))
    #expect(
      Set(vm.state.pendingAttachments.map(\.sourceUri))
        == [TestSources.photo, TestSources.document])
    #expect(vm.state.pendingAttachments.count == 2)
    #expect(vm.state.messageInput == "look at this")
    #expect(fixture.sendAttachments.calls.isEmpty)
    #expect(fixture.sendMessage.calls.isEmpty)
  }

  @Test("should add shared text after what the user already typed")
  func sharedTextGoesAfterTheDraft() async {
    let vm = await fixture.directViewModel()
    vm.updateMessageInput("see")

    vm.onSharedIn(SharedContent(text: "https://example.com"))
    #expect(await settle(vm))

    #expect(vm.state.messageInput == "see\nhttps://example.com")
    #expect(vm.state.pendingAttachments.isEmpty)
    #expect(fixture.classifyPickedAttachments.calls.isEmpty, "a text asks the pickers nothing")
  }

  @Test("a share asked for before the chat loaded waits for it, then goes in (iOS-only)")
  func sharedInWaitsForTheConversation() async {
    // Given a chat whose conversation has not arrived, and a clock that does not move, so the 3
    // second wait for it never runs out on a loaded machine
    fixture.clock = TestClock()
    let feed = SupportFeed<Conversation?>(nil)
    fixture.getConversationById.stub(answer: { _ in feed.stream() })
    fixture.classifyEveryPickAsFile()
    let vm = fixture.makeViewModel()
    vm.onAppear()

    // When the share is handed over first
    vm.onSharedIn(SharedContent(documents: [TestSources.document], text: "waiting"))
    await Task.yield()
    #expect(vm.state.messageInput == "", "nothing goes in before the conversation is known")

    // Then it goes in once the conversation arrives
    feed.value = ChatFixture.didConversation()
    #expect(await waitUntil { vm.state.pendingAttachments.count == 1 })
    #expect(vm.state.messageInput == "waiting")
    #expect(fixture.pickStaging.discarded.isEmpty)
  }

  @Test("onSharedIn changes no state before its job starts (iOS-only)")
  func sharedInChangesNothingAtOnce() async {
    // It is called while a view body builds the view model, where a change would be a state
    // change during a view update
    let vm = await fixture.directViewModel()

    vm.onSharedIn(SharedContent(media: [TestSources.photo], text: "look"))

    #expect(vm.state.messageInput == "")
    #expect(vm.state.pendingAttachments.isEmpty)
    #expect(!vm.state.isAddingAttachments)
    #expect(await settle(vm))
  }

  @Test("a share that arrives after the chat was cleared is handed back (iOS-only)")
  func sharedInAfterClear() async {
    let vm = await fixture.directViewModel()
    vm.clear()

    vm.onSharedIn(SharedContent(media: [TestSources.photo], documents: [TestSources.document]))

    #expect(fixture.pickStaging.discarded == [TestSources.photo, TestSources.document])
    #expect(fixture.classifyPickedAttachments.calls.isEmpty)
  }

  @Test("a share still waiting when the chat is cleared is handed back (iOS-only)")
  func sharedInWaitingWhenCleared() async {
    fixture.clock = TestClock()
    let feed = SupportFeed<Conversation?>(nil)
    fixture.getConversationById.stub(answer: { _ in feed.stream() })
    let vm = fixture.makeViewModel()
    vm.onAppear()
    vm.onSharedIn(SharedContent(media: [TestSources.photo], documents: [TestSources.document]))

    vm.clear()

    #expect(fixture.pickStaging.discarded == [TestSources.photo, TestSources.document])
  }

  @Test("a share with no items leaves an item still being read alone (iOS-only)")
  func textOnlyShareDoesNotEndAnAdd() async {
    let vm = await fixture.directViewModel()
    vm.onPicksStaging()
    #expect(vm.state.isAddingAttachments)

    vm.onSharedIn(SharedContent(text: "words"))
    #expect(await settle(vm))

    #expect(vm.state.isAddingAttachments, "the picks being staged are still on their way")
  }

  // MARK: Send

  @Test("should clear a pending reply when attachments are sent, sending no quote with them")
  func clearsAPendingReplyWhenAttachmentsAreSent() async {
    // Given a reply picked on a message of this chat, and a held file
    fixture.stubMessages([ChatFixture.didMessage(id: "orig", senderId: ChatFixture.otherDid)])
    let vm = await fixture.directViewModel()
    vm.startReply("orig")
    #expect(vm.state.replyingTo?.id == "orig")
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.document, kind: .file), fromPhotoPicker: false)

    // When
    vm.sendMessage()
    #expect(await settle(vm))

    // Then
    #expect(fixture.sendAttachments.calls.count == 1)
    #expect(vm.state.replyingTo == nil)
  }

  @Test("should send the held items with the caption and clear both")
  func sendsItemsWithCaption() async throws {
    // Given a photo, a camera photo and a file, and a caption
    let vm = await fixture.directViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true)
    fixture.keepEveryFrame()
    vm.onPhotoCaptured(jpeg: Data(count: 3), rotationDegrees: 0)
    // Kept before the document is picked, so the selection's order is the user's
    #expect(await settle(vm))
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.document, kind: .file), fromPhotoPicker: false)
    vm.updateMessageInput("  The second page  ")
    #expect(vm.state.canSendDraft)

    // When
    vm.sendMessage()
    #expect(await settle(vm))

    // Then the use case gets the items in order with their kinds, the caption trimmed; the text
    // path is not used
    let params = try #require(fixture.sendAttachments.calls.first)
    #expect(fixture.sendAttachments.calls.count == 1)
    #expect(params.conversationId == ChatFixture.conversationId)
    #expect(params.senderId == ChatFixture.ownDid)
    #expect(params.caption == "The second page")
    #expect(
      params.items == [
        OutgoingAttachment(sourceUri: TestSources.photo, kind: .image),
        OutgoingAttachment(sourceUri: TestSources.capture, kind: .image),
        OutgoingAttachment(sourceUri: TestSources.document, kind: .file),
      ])
    #expect(params.voiceNote == nil)
    #expect(fixture.sendMessage.calls.isEmpty)
    #expect(vm.state.messageInput == "")
    #expect(vm.state.pendingAttachments.isEmpty)
    // The frame is the message's now: nothing drops it
    #expect(!fixture.capturedPhotos.calls.contains(.discard(sourceUri: TestSources.capture)))
  }

  @Test("should send items with no caption as nil")
  func noCaptionIsNil() async throws {
    let vm = await fixture.directViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.document, kind: .file), fromPhotoPicker: false)
    #expect(vm.state.canSendDraft, "Send is offered for items alone")

    vm.sendMessage()
    #expect(await settle(vm))

    let params = try #require(fixture.sendAttachments.calls.first)
    #expect(params.caption == nil)
  }

  @Test("should send only the photo whose send-as-file is on as a file, marked as such")
  func sendAsFileOnOnePhoto() async throws {
    // Given two photos and a document; "send as file" on the first photo alone
    let vm = await fixture.directViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true)
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo2, kind: .image), fromPhotoPicker: true)
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.document, kind: .file), fromPhotoPicker: false)
    let pending = vm.state.pendingAttachments
    try #require(pending.count == 3)
    vm.onSendAsFileChanged(pending[0], sendAsFile: true)
    #expect(vm.state.pendingAttachments.map(\.sendAsFile) == [true, false, false])

    // When
    vm.sendMessage()
    #expect(await settle(vm))

    // Then that photo is a file carrying the flag; the other photo is re-encoded; the document is
    // a plain file
    let params = try #require(fixture.sendAttachments.calls.first)
    #expect(
      params.items == [
        OutgoingAttachment(sourceUri: pending[0].sourceUri, kind: .file, sentAsFile: true),
        OutgoingAttachment(sourceUri: pending[1].sourceUri, kind: .image),
        OutgoingAttachment(sourceUri: pending[2].sourceUri, kind: .file),
      ])
  }

  @Test("should send an animated picture as a file marked sent as a file")
  func animatedAsFile() async throws {
    let vm = await fixture.directViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.animated, kind: .file, sentAsFile: true),
      fromPhotoPicker: true)
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.document, kind: .file), fromPhotoPicker: false)

    vm.sendMessage()
    #expect(await settle(vm))

    let params = try #require(fixture.sendAttachments.calls.first)
    #expect(
      params.items == [
        OutgoingAttachment(sourceUri: TestSources.animated, kind: .file, sentAsFile: true),
        OutgoingAttachment(sourceUri: TestSources.document, kind: .file),
      ])
  }

  @Test("should drop a photo's send-as-file with the photo, so the next photo goes as a photo")
  func sendAsFileGoesWithPhoto() async throws {
    // Given "send as file" on a photo, which is then removed, and another photo picked
    let vm = await fixture.directViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true)
    let photo = try #require(vm.state.pendingAttachments.first)
    vm.onSendAsFileChanged(photo, sendAsFile: true)
    vm.onRemoveAttachment(try #require(vm.state.pendingAttachments.first))
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo2, kind: .image), fromPhotoPicker: true)

    // When
    vm.sendMessage()
    #expect(await settle(vm))

    // Then
    let params = try #require(fixture.sendAttachments.calls.first)
    #expect(params.items == [OutgoingAttachment(sourceUri: TestSources.photo2, kind: .image)])
  }

  @Test("should offer no send-as-file for a camera photo or a file")
  func noSendAsFileForCameraOrFile() async throws {
    // Given a camera photo and a document held
    let vm = await fixture.directViewModel()
    fixture.keepEveryFrame()
    vm.onPhotoCaptured(jpeg: Data(count: 3), rotationDegrees: 0)
    #expect(await settle(vm))
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.document, kind: .file), fromPhotoPicker: false)
    let pending = vm.state.pendingAttachments
    try #require(pending.count == 2)
    let (camera, document) = (pending[0], pending[1])
    #expect(!camera.offersSendAsFile)
    #expect(!document.offersSendAsFile)

    // When the choice is asked of them anyway
    vm.onSendAsFileChanged(camera, sendAsFile: true)
    vm.onSendAsFileChanged(document, sendAsFile: true)
    #expect(vm.state.pendingAttachments.map(\.sendAsFile) == [false, false])
    vm.sendMessage()
    #expect(await settle(vm))

    // Then neither took it: the frame is re-encoded as a photo, the document is a plain file
    let params = try #require(fixture.sendAttachments.calls.first)
    #expect(
      params.items == [
        OutgoingAttachment(sourceUri: TestSources.capture, kind: .image),
        OutgoingAttachment(sourceUri: TestSources.document, kind: .file),
      ])
  }

  @Test(
    "should bring each photo's send-as-file back with the selection when the use case refuses")
  func sendAsFileComesBack() async throws {
    let vm = await fixture.directViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true)
    vm.onSendAsFileChanged(try #require(vm.state.pendingAttachments.first), sendAsFile: true)
    fixture.sendAttachments.stub(
      throwing: AppError.validationError(
        message: "refused", field: SendAttachmentsUseCase.fieldItems))

    vm.sendMessage()
    #expect(await settle(vm))

    #expect(vm.state.pendingAttachments.map(\.sendAsFile) == [true])
  }

  @Test("should keep the draft and say the caption is too long rather than send it")
  func captionTooLong() async {
    let vm = await fixture.directViewModel()
    let toasts = StreamLog(vm.transientMessages)
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.document, kind: .file), fromPhotoPicker: false)
    let caption = String(repeating: "x", count: 1_001)
    vm.updateMessageInput(caption)

    vm.sendMessage()
    #expect(await settle(vm))

    #expect(fixture.sendAttachments.calls.isEmpty)
    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.errorMessageTooLong])
    #expect(vm.state.messageInput == caption)
    #expect(vm.state.pendingAttachments.count == 1)
  }

  @Test("should bring the selection back and say why when the use case refuses")
  func selectionComesBackWithReason() async {
    // Given the conversation closed between the pick and the send
    let vm = await fixture.directViewModel()
    let toasts = StreamLog(vm.transientMessages)
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.document, kind: .file), fromPhotoPicker: false)
    vm.updateMessageInput("a caption")
    fixture.sendAttachments.stub(
      throwing: AppError.validationError(
        message: "This conversation takes no attachments from this build",
        field: SendAttachmentsUseCase.fieldConversation))

    // When
    vm.sendMessage()
    #expect(await settle(vm))

    // Then nothing was stored, so nothing is lost
    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorNotAvailable])
    #expect(
      vm.state.pendingAttachments == [
        PendingAttachment(sourceUri: TestSources.document, kind: .file, origin: .document)
      ])
    #expect(vm.state.messageInput == "a caption")
  }

  @Test("should map the use case's other refusals to their texts")
  func otherRefusals() async {
    let vm = await fixture.directViewModel()
    let toasts = StreamLog(vm.transientMessages)
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.document, kind: .file), fromPhotoPicker: false)
    let refusals: [(String?, L10nKey)] = [
      (SendAttachmentsUseCase.fieldItems, .attachmentErrorTooManyItems),
      (SendAttachmentsUseCase.fieldCaption, .errorMessageTooLong),
      (nil, .attachmentErrorNotSent),
    ]

    for (field, _) in refusals {
      fixture.sendAttachments.stub(
        throwing: AppError.validationError(message: "refused", field: field))
      vm.sendMessage()
      #expect(await settle(vm))
    }

    #expect(await toasts.waitFor(count: refusals.count))
    #expect(toasts.elements == refusals.map(\.1))
  }

  @Test("should still send a plain text when nothing is held")
  func plainTextStillSends() async {
    let vm = await fixture.directViewModel()
    vm.updateMessageInput("hello")

    vm.sendMessage()
    #expect(await settle(vm))

    #expect(fixture.sendMessage.calls.count == 1)
    #expect(fixture.sendAttachments.calls.isEmpty)
  }

  @Test("should drop the held camera frames when the screen goes")
  func dropsFramesWhenScreenGoes() async {
    let vm = await fixture.directViewModel()
    fixture.keepEveryFrame()
    vm.onPhotoCaptured(jpeg: Data(count: 3), rotationDegrees: 0)
    #expect(await settle(vm))

    // When the view model goes, as the chat's does when the chat is left
    vm.clear()

    // Then
    #expect(fixture.capturedPhotos.calls.contains(.discard(sourceUri: TestSources.capture)))
  }

  // MARK: The sheet, the hint and the camera going (iOS-only)

  @Test("the sheet's dismissal closes it (iOS-only)")
  func sheetDismissed() async {
    let vm = await fixture.directViewModel()
    vm.onAttachClicked()
    #expect(vm.state.showAttachSheet)

    vm.onAttachSheetDismissed()

    #expect(!vm.state.showAttachSheet)
  }

  @Test("closing the camera takes it away and keeps what is held (iOS-only)")
  func cameraClosed() async {
    let vm = await fixture.directViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.document, kind: .file), fromPhotoPicker: false)
    vm.onCameraRequested()
    #expect(vm.state.showCamera)

    vm.onCameraClosed()

    #expect(!vm.state.showCamera)
    #expect(vm.state.pendingAttachments.map(\.sourceUri) == [TestSources.document])
  }

  // MARK: Fixtures

  /// The group of `ChatFixture.groupConversation()`, whose member table names us, Mark and Ana.
  func stubGroupOfThree() {
    fixture.stubConversation(ChatFixture.groupConversation())
    fixture.stubGroupMembers([
      GroupMember(name: "Current User", groupDid: ChatFixture.ownGroupDid),
      GroupMember(name: "Mark", groupDid: ChatFixture.peerGroupDid),
      GroupMember(name: "Ana", groupDid: Self.anaGroupDid),
    ])
  }

  /// A pick the classifier decided as `kind`, unnamed and unsized.
  nonisolated static func pick(_ uri: String, _ kind: AttachmentKind) -> ClassifiedPick {
    ClassifiedPick(
      item: OutgoingAttachment(sourceUri: uri, kind: kind), displayName: nil, size: nil)
  }
}
