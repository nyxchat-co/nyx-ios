import Foundation
import NyxDesignSystem
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// What a whistle source can send (`docs/protocols/attachments.md`): the controls the
/// thread's record offers, the photo warning and a document's sheet before anything goes, the voice
/// warning, the organisation's refusals, and an organisation's image that downloads only on a tap.
/// nyx-android's `ChatViewModelWhistleAttachmentsTest`, case for case.
///
/// Android's `MutableStateFlow` of the thread's record is a `SupportFeed` in the cases that push a
/// newer record, and a stream that ends after its one value elsewhere.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelWhistleAttachmentsTests {
  nonisolated private static let ownDid = "did:peer:2.Ez6LSpWhistleSelf"
  nonisolated private static let threadDid = "did:peer:2.Ez6LSpThread"
  nonisolated private static let orgImage = "org-image-1"

  private let fixture = ChatFixture()

  // MARK: Gating

  @Test("should hide the attach control and the mic while the thread's record is unknown")
  func hiddenWhileUnknown() async {
    let vm = await whistleViewModel(.unknown)

    #expect(vm.state.attachAvailability == .hidden)
    #expect(vm.state.voiceAvailability == .hidden)
    #expect(!vm.state.showsVoiceRecorder)
    #expect(
      fixture.whistleAttachments.calls.contains(
        .observeSupport(conversationId: ChatFixture.conversationId)))
  }

  @Test("should hide the attach control and the mic when the organisation lists no attachments")
  func hiddenWhenUnsupported() async {
    let vm = await whistleViewModel(.unsupported)

    #expect(vm.state.attachAvailability == .hidden)
    #expect(vm.state.voiceAvailability == .hidden)
  }

  @Test(
    "should offer the camera and the photos for images, the files for files and the mic for voice, each alone"
  )
  func offersEachKindAlone() async {
    // Images only: the control opens on the camera and the photos
    let feed = SupportFeed(ChatFixture.receives(.image))
    let vm = await whistleViewModel(following: feed)
    #expect(vm.state.attachAvailability == .available)
    #expect(vm.state.offersPhotos)
    #expect(!vm.state.offersFiles)
    #expect(!vm.state.offersVideo)
    #expect(vm.state.voiceAvailability == .hidden)

    // Files only: the control opens on the files
    await push(ChatFixture.receives(.file), to: feed, of: vm)
    #expect(vm.state.attachAvailability == .available)
    #expect(!vm.state.offersPhotos)
    #expect(vm.state.offersFiles)
    #expect(vm.state.voiceAvailability == .hidden)

    // Voice only: the mic, and no attach control
    await push(ChatFixture.receives(.voice), to: feed, of: vm)
    #expect(vm.state.attachAvailability == .hidden)
    #expect(vm.state.voiceAvailability == .available)
    #expect(vm.state.showsVoiceRecorder)
  }

  @Test("should never offer video or send-as-file, even when the record lists video")
  func neverVideoOrSendAsFile() async {
    let vm = await whistleViewModel(ChatFixture.receivesAll)

    #expect(!vm.state.offersVideo)
    #expect(!vm.state.offersSendAsFile)
  }

  @Test("should follow a later features that changes the record, without reopening the chat")
  func followsLaterFeatures() async {
    // Given nothing on record
    let feed = SupportFeed(PeerAttachmentSupport.unknown)
    let vm = await whistleViewModel(following: feed)
    #expect(vm.state.attachAvailability == .hidden)

    // When the thread DID's features arrive
    await push(ChatFixture.receives(.image, .file), to: feed, of: vm)

    // Then
    #expect(vm.state.attachAvailability == .available)

    // When a later one takes attachments away again
    await push(.unsupported, to: feed, of: vm)

    // Then
    #expect(vm.state.attachAvailability == .hidden)
  }

  @Test("should hide both controls while the whistle is still pending")
  func hiddenWhilePending() async {
    let vm = await whistleViewModel(status: .pending)

    #expect(vm.state.attachAvailability == .hidden)
    #expect(vm.state.voiceAvailability == .hidden)
  }

  @Test("should refuse an animated picture from the Photo Picker and keep the still photo")
  func refusesAnimatedPicture() async {
    // Given
    let vm = await whistleViewModel()
    let toasts = StreamLog(vm.transientMessages)
    fixture.classifyPickedAttachments.stub(
      ClassifiedPicks(
        items: [
          ClassifiedPick(
            item: OutgoingAttachment(sourceUri: TestSources.photo, kind: .image),
            displayName: "IMG_1.jpg", size: 1_000),
          ClassifiedPick(
            item: OutgoingAttachment(
              sourceUri: TestSources.animated, kind: .file, sentAsFile: true),
            displayName: "dance.gif", size: 2_000),
        ],
        tooLarge: []))

    // When
    vm.onPhotosPicked([TestSources.photo, TestSources.animated])
    #expect(await settle(vm))

    // Then only the still photo is held, and the source is told why the other is not
    #expect(vm.state.pendingAttachments.map(\.sourceUri) == [TestSources.photo])
    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorNotAccepted])
  }

  @Test("should refuse a document where the thread takes no files")
  func refusesDocumentWithoutFiles() async {
    let vm = await whistleViewModel(ChatFixture.receives(.image))
    let toasts = StreamLog(vm.transientMessages)
    await holdDocument(vm, TestSources.document, "minutes.docx")

    #expect(vm.state.pendingAttachments.isEmpty)
    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorNotAccepted])
  }

  @Test("should leave a photo's send-as-file off in a whistle thread")
  func sendAsFileStaysOff() async throws {
    let vm = await whistleViewModel()
    await holdPhoto(vm, TestSources.photo)

    vm.onSendAsFileChanged(try #require(vm.state.pendingAttachments.first), sendAsFile: true)

    #expect(vm.state.pendingAttachments.map(\.sendAsFile) == [false])
  }

  @Test("should take a pasted image as a photo in a whistle thread and warn before it is sent")
  func pastedImageIsAPhotoWithTheWarning() async {
    let vm = await whistleViewModel()
    fixture.classifyPickedAttachments.stub(answer: { params in
      ClassifiedPicks(
        items: params.uris.map {
          ClassifiedPick(
            item: OutgoingAttachment(sourceUri: $0, kind: .image), displayName: nil, size: nil)
        },
        tooLarge: [])
    })

    vm.onImagePasted(ChatViewModelPasteTests.png)
    #expect(await settle(vm))
    vm.updateMessageInput("Here")
    vm.sendMessage()
    #expect(await settle(vm))

    #expect(vm.state.pendingAttachments.map(\.kind) == [.image])
    #expect(vm.state.whistleConfirmation == WhistleConfirmation(.photo))
    #expect(fixture.sendAttachments.calls.isEmpty)
  }

  // MARK: The photo warning

  @Test("should show the photo warning before the first photo, and send nothing until Continue")
  func photoWarningBeforeFirstPhoto() async throws {
    // Given
    let vm = await whistleViewModel()
    await holdPhoto(vm, TestSources.photo)
    vm.updateMessageInput("Here")

    // When
    vm.sendMessage()
    #expect(await settle(vm))

    // Then the warning is up and nothing left
    #expect(vm.state.whistleConfirmation == WhistleConfirmation(.photo))
    #expect(fixture.sendAttachments.calls.isEmpty)
    #expect(vm.state.pendingAttachments.count == 1)

    // When Continue
    vm.onWhistleWarningConfirmed()
    #expect(await settle(vm))

    // Then the photo goes, as a photo, with its caption
    let params = try #require(fixture.sendAttachments.calls.first)
    #expect(fixture.sendAttachments.calls.count == 1)
    #expect(params.items == [OutgoingAttachment(sourceUri: TestSources.photo, kind: .image)])
    #expect(params.caption == "Here")
    #expect(vm.state.whistleConfirmation == nil)
    #expect(vm.state.pendingAttachments.isEmpty)
    #expect(vm.state.messageInput == "")
  }

  @Test(
    "should send nothing and keep the selection and the draft when the photo warning is cancelled")
  func photoWarningCancelled() async {
    // Given
    let vm = await whistleViewModel()
    await holdPhoto(vm, TestSources.photo)
    vm.updateMessageInput("Here")
    vm.sendMessage()
    #expect(await settle(vm))

    // When
    vm.onWhistleWarningDismissed()
    #expect(await settle(vm))

    // Then
    #expect(fixture.sendAttachments.calls.isEmpty)
    #expect(vm.state.whistleConfirmation == nil)
    #expect(vm.state.pendingAttachments.map(\.sourceUri) == [TestSources.photo])
    #expect(vm.state.messageInput == "Here")

    // And a later Continue that arrives anyway sends nothing either
    vm.onWhistleWarningConfirmed()
    #expect(await settle(vm))
    #expect(fixture.sendAttachments.calls.isEmpty)
  }

  @Test("should send a photo at once once the source has sent an image in the thread")
  func noWarningOnceAnImageWent() async {
    // Given
    fixture.whistleAttachments.stub { $0.hasSentImage = { _ in true } }
    let vm = await whistleViewModel()
    await holdPhoto(vm, TestSources.photo)

    // When
    vm.sendMessage()
    #expect(await settle(vm))

    // Then no warning
    #expect(vm.state.whistleConfirmation == nil)
    #expect(fixture.sendAttachments.calls.count == 1)
  }

  @Test("should show the photo warning when whether a photo went out cannot be read")
  func warningWhenUnreadable() async {
    // Given the thread's sent images are not readable
    fixture.whistleAttachments.stub { $0.hasSentImage = { _ in throw TestFailure("read failed") } }
    let vm = await whistleViewModel()
    await holdPhoto(vm, TestSources.photo)

    // When
    vm.sendMessage()
    #expect(await settle(vm))

    // Then a warning too many is the safe side, and nothing goes before Continue
    #expect(vm.state.whistleConfirmation == WhistleConfirmation(.photo))
    #expect(fixture.sendAttachments.calls.isEmpty)
  }

  @Test("should show the photo warning once for several photos")
  func oneWarningForSeveralPhotos() async {
    let vm = await whistleViewModel()
    await holdPhoto(vm, TestSources.photo)
    await holdPhoto(vm, TestSources.photo2)

    vm.sendMessage()
    #expect(await settle(vm))

    #expect(vm.state.whistleConfirmations == [WhistleConfirmation(.photo)])
  }

  @Test("should keep the warning across a rotation, as the ViewModel holds it")
  func warningKeptByViewModel() async {
    let vm = await whistleViewModel()
    await holdPhoto(vm, TestSources.photo)
    vm.sendMessage()
    #expect(await settle(vm))

    // A recreated screen reads the same state
    #expect(vm.state.whistleConfirmation?.warning == .photo)
  }

  // MARK: Documents

  @Test(
    "should show a sheet for the document, its name choice off, and send it as a generic name on Send"
  )
  func documentSheetGenericName() async throws {
    // Given
    let vm = await whistleViewModel()
    await holdDocument(vm, TestSources.document, "minutes.docx")

    // When
    vm.sendMessage()
    #expect(await settle(vm))

    // Then the sheet names the document, with the choice off
    #expect(
      vm.state.whistleConfirmation
        == WhistleConfirmation(
          .document, sourceUri: TestSources.document, displayName: "minutes.docx",
          keepOriginalName: false))
    #expect(fixture.sendAttachments.calls.isEmpty)

    // When Send
    vm.onWhistleWarningConfirmed()
    #expect(await settle(vm))

    // Then
    let params = try #require(fixture.sendAttachments.calls.first)
    #expect(
      params.items == [
        OutgoingAttachment(sourceUri: TestSources.document, kind: .file, keepOriginalName: false)
      ])
  }

  @Test("should send the document under its picked name when the source keeps it")
  func documentKeepsName() async throws {
    let vm = await whistleViewModel()
    await holdDocument(vm, TestSources.document, "minutes.docx")
    vm.sendMessage()
    #expect(await settle(vm))

    vm.onKeepOriginalNameChanged(true)
    #expect(vm.state.whistleConfirmation?.keepOriginalName == true)
    vm.onWhistleWarningConfirmed()
    #expect(await settle(vm))

    let params = try #require(fixture.sendAttachments.calls.first)
    #expect(
      params.items == [
        OutgoingAttachment(sourceUri: TestSources.document, kind: .file, keepOriginalName: true)
      ])
  }

  @Test("should show the photo warning, then a sheet per document, each with its own choice")
  func warningThenSheetPerDocument() async throws {
    // Given a photo and two documents
    let vm = await whistleViewModel()
    await holdPhoto(vm, TestSources.photo)
    await holdDocument(vm, TestSources.document, "minutes.docx")
    await holdDocument(vm, TestSources.document2, "ledger.xlsx")

    // When
    vm.sendMessage()
    #expect(await settle(vm))

    // Then in order: the photo, then each document
    #expect(vm.state.whistleConfirmations.map(\.warning) == [.photo, .document, .document])
    vm.onWhistleWarningConfirmed()
    #expect(await settle(vm))
    #expect(vm.state.whistleConfirmation?.displayName == "minutes.docx")
    vm.onKeepOriginalNameChanged(true)
    vm.onWhistleWarningConfirmed()
    #expect(await settle(vm))
    #expect(vm.state.whistleConfirmation?.displayName == "ledger.xlsx")
    #expect(vm.state.whistleConfirmation?.keepOriginalName == false)
    #expect(fixture.sendAttachments.calls.isEmpty)
    vm.onWhistleWarningConfirmed()
    #expect(await settle(vm))

    // Then one message, the first document's name kept and the second's not
    let params = try #require(fixture.sendAttachments.calls.first)
    #expect(fixture.sendAttachments.calls.count == 1)
    #expect(
      params.items == [
        OutgoingAttachment(sourceUri: TestSources.photo, kind: .image),
        OutgoingAttachment(sourceUri: TestSources.document, kind: .file, keepOriginalName: true),
        OutgoingAttachment(sourceUri: TestSources.document2, kind: .file, keepOriginalName: false),
      ])
  }

  @Test(
    "should send nothing when the second document's sheet is cancelled, and ask again from the start"
  )
  func secondSheetCancelled() async {
    // Given
    let vm = await whistleViewModel()
    await holdDocument(vm, TestSources.document, "minutes.docx")
    await holdDocument(vm, TestSources.document2, "ledger.xlsx")
    vm.sendMessage()
    #expect(await settle(vm))
    vm.onKeepOriginalNameChanged(true)
    vm.onWhistleWarningConfirmed()
    #expect(await settle(vm))

    // When
    vm.onWhistleWarningDismissed()
    #expect(await settle(vm))

    // Then
    #expect(fixture.sendAttachments.calls.isEmpty)
    #expect(
      vm.state.pendingAttachments.map(\.sourceUri) == [TestSources.document, TestSources.document2])

    // And the next Send starts with the first sheet again, its choice off
    vm.sendMessage()
    #expect(await settle(vm))
    #expect(
      vm.state.whistleConfirmation
        == WhistleConfirmation(
          .document, sourceUri: TestSources.document, displayName: "minutes.docx"))
  }

  @Test("should leave a pick that lands while the warnings are up for the next send")
  func lateLandingPickWaits() async throws {
    // Given
    let vm = await whistleViewModel()
    await holdPhoto(vm, TestSources.photo)
    vm.sendMessage()
    #expect(await settle(vm))

    // When a slow pick lands under the warning, then Continue
    await holdDocument(vm, TestSources.document, "minutes.docx")
    vm.onWhistleWarningConfirmed()
    #expect(await settle(vm))

    // Then what was warned about went, and the late document waits for its own sheet
    let params = try #require(fixture.sendAttachments.calls.first)
    #expect(params.items.map(\.sourceUri) == [TestSources.photo])
    #expect(vm.state.pendingAttachments.map(\.sourceUri) == [TestSources.document])
  }

  // MARK: Voice

  @Test("should show the voice warning with a held voice note, and only in a whistle thread")
  func voiceWarning() async {
    // Given
    let vm = await whistleViewModel()
    #expect(!vm.state.showsVoiceWarning)
    fixture.stopVoiceRecording.stub(
      .recorded(
        draft: FakeVoiceNoteDraft(durationMs: 7_000, waveform: [10, 90, 40], paddedSize: 4_096)))

    // When a note is recorded and held
    vm.onVoiceRecordPressed()
    #expect(await settle(vm))
    vm.onVoiceRecordReleased()
    #expect(await settle(vm))

    // Then
    #expect(vm.state.showsVoiceWarning)

    // When it is sent
    vm.sendMessage()
    #expect(await settle(vm))

    // Then straight away, alone, and the warning goes with it
    #expect(fixture.sendAttachments.calls.count == 1)
    #expect(!vm.state.showsVoiceWarning)
  }

  // MARK: Refusals

  @Test(
    "should say the organisation does not accept the file for every whistle refusal, bringing the selection back"
  )
  func everyRefusalIsNotAccepted() async {
    fixture.whistleAttachments.stub { $0.hasSentImage = { _ in true } }
    let vm = await whistleViewModel()
    let toasts = StreamLog(vm.transientMessages)

    for (index, refusal) in AttachmentRefusal.allCases.enumerated() {
      await holdPhoto(vm, TestSources.photo)
      fixture.sendAttachments.stub(throwing: refusal.error())

      vm.sendMessage()
      #expect(await settle(vm))

      #expect(await toasts.waitFor(count: index + 1), "\(refusal)")
      #expect(toasts.elements.last == .attachmentErrorNotAccepted, "\(refusal)")
      #expect(vm.state.pendingAttachments.map(\.sourceUri) == [TestSources.photo], "\(refusal)")
    }
  }

  // MARK: Organisation images

  @Test("should hand an organisation image to the download job only when its Download is tapped")
  func organisationImageDownloadsOnTap() async {
    // Given
    fixture.downloadAttachment.stub(true)
    let vm = await whistleViewModel()
    let image = NyxDomain.Attachment(
      id: Self.orgImage, index: 0, kind: .image, mediaType: "image/jpeg", sniffedType: nil,
      filename: nil, size: 2_097_152, width: 2048, height: 1536, durationMs: nil,
      transferState: .remote, transferredBytes: 0, peerFetchState: nil
    )
    .toAttachmentUi(
      messageId: "org-message", isOwn: false, messageStatus: .delivered,
      canExport: vm.state.canExportAttachments, isWhistle: true)
    #expect(fixture.downloadAttachment.calls.isEmpty)

    // When
    vm.onAttachmentAction(image, .download)
    #expect(await settle(vm))

    // Then the tap is what asks, and the tile offers nothing that would let it out
    #expect(
      fixture.downloadAttachment.calls == [DownloadAttachmentParams(attachmentId: Self.orgImage)])
    #expect(!image.actions.contains(.export))
  }

  // MARK: Shared into the chat

  @Test(
    "should refuse a shared document where the thread's record has no file, keeping the shared text"
  )
  func sharedDocumentRefusedWhereTheRecordHasNoFile() async {
    let vm = await whistleViewModel(ChatFixture.receives(.image))
    let toasts = StreamLog(vm.transientMessages)
    fixture.classifyPickedAttachments.stub(
      ClassifiedPicks(
        items: [
          ClassifiedPick(
            item: OutgoingAttachment(sourceUri: TestSources.document, kind: .file),
            displayName: "a.pdf", size: 40_000)
        ],
        tooLarge: []))

    vm.onSharedIn(SharedContent(documents: [TestSources.document], text: "for you"))
    #expect(await settle(vm))

    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorNotAccepted])
    #expect(vm.state.pendingAttachments.isEmpty)
    #expect(vm.state.messageInput == "for you")
  }

  @Test(
    "should add nothing to a conversation that never loads, and say attachments are not available")
  func sharedInNeverLoads() async {
    // Given a conversation the row of which never arrives
    let clock = TestClock()
    fixture.clock = clock
    fixture.stubConversation(nil)
    let vm = fixture.makeViewModel()
    vm.onAppear()
    #expect(await settle(vm))
    let toasts = StreamLog(vm.transientMessages)

    // When a share comes, and the time it waits for the gates runs out
    vm.onSharedIn(SharedContent(media: [TestSources.photo], text: "hello"))
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: ChatViewModel.sharedInReadyTimeout)
    #expect(await settle(vm))

    // Then nothing is in the composer, and every copy is handed back
    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.attachmentErrorNotAvailable])
    #expect(vm.state.pendingAttachments.isEmpty)
    #expect(vm.state.messageInput == "")
    #expect(fixture.classifyPickedAttachments.calls.isEmpty)
    #expect(fixture.pickStaging.discarded == [TestSources.photo])
  }

  @Test(
    "a share into a whistle waits for the thread's record, and the timeout is Android's 3 seconds (iOS-only)"
  )
  func sharedInWaitsForTheRecord() async {
    // Given a whistle whose record has not arrived
    let clock = TestClock()
    fixture.clock = clock
    let (record, recordSource) = AsyncThrowingStream.makeStream(
      of: PeerAttachmentSupport.self, throwing: (any Error).self)
    fixture.whistleAttachments.stub { $0.observeSupport = { _ in record } }
    fixture.stubConversation(Self.whistle(.active))
    fixture.classifyEveryPickAsFile()
    let vm = fixture.makeViewModel()
    vm.onAppear()
    #expect(await waitUntil { vm.state.conversation != nil })
    #expect(ChatViewModel.sharedInReadyTimeout == .milliseconds(3_000))

    // When the share is handed over
    vm.onSharedIn(SharedContent(text: "hello"))
    #expect(await clock.waitForSleepers(1))

    // Then it goes in when the record arrives, whatever the record says
    #expect(vm.state.messageInput == "")
    recordSource.yield(ChatFixture.receives(.image, .file))
    #expect(await waitUntil { vm.state.messageInput == "hello" })
    recordSource.finish()
  }

  // MARK: Fixtures

  /// A loaded, active whistle thread whose record is `support`, the stream ending after it:
  /// Android's `whistleViewModel(support)`.
  private func whistleViewModel(
    _ support: PeerAttachmentSupport = ChatFixture.receives(.image, .voice, .file),
    status: ConversationStatus = .active
  ) async -> ChatViewModel {
    fixture.whistleAttachments.stub { $0.observeSupport = { _ in TestStreams.of(support) } }
    fixture.stubConversation(Self.whistle(status))
    return await fixture.appearedViewModel(open: 0)
  }

  /// A loaded, active whistle thread whose record follows `feed`, which stays open.
  private func whistleViewModel(following feed: SupportFeed<PeerAttachmentSupport>) async
    -> ChatViewModel
  {
    fixture.whistleAttachments.stub { $0.observeSupport = { _ in feed.stream() } }
    fixture.stubConversation(Self.whistle(.active))
    let vm = await fixture.appearedViewModel(open: 1)
    #expect(await waitUntil { vm.state.whistleAttachmentSupport == feed.value })
    return vm
  }

  /// Pushes `record` as the thread's newer features and waits for the view model to take it.
  private func push(
    _ record: PeerAttachmentSupport, to feed: SupportFeed<PeerAttachmentSupport>,
    of vm: ChatViewModel
  ) async {
    feed.value = record
    #expect(await waitUntil { vm.state.whistleAttachmentSupport == record })
  }

  private func holdPhoto(_ vm: ChatViewModel, _ uri: String) async {
    await fixture.hold(vm, OutgoingAttachment(sourceUri: uri, kind: .image), fromPhotoPicker: true)
  }

  private func holdDocument(_ vm: ChatViewModel, _ uri: String, _ name: String) async {
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: uri, kind: .file), fromPhotoPicker: false,
      displayName: name, size: 40_000)
  }

  /// The whistle thread with the Nyx Demo Desk, in `status`.
  private nonisolated static func whistle(_ status: ConversationStatus) -> Conversation {
    var whistle = ChatFixture.testConversation()
    whistle.name = "Nyx Demo Desk"
    whistle.type = .whistle
    whistle.status = status
    whistle.participants = [
      Participant(
        userId: ownDid, displayName: "Current User", avatarUrl: nil, role: .owner, joinedAt: 0,
        isCurrentUser: true),
      Participant(
        userId: threadDid, displayName: "Nyx Demo Desk", avatarUrl: nil, role: .member,
        joinedAt: 0, isCurrentUser: false),
    ]
    return whistle
  }
}
