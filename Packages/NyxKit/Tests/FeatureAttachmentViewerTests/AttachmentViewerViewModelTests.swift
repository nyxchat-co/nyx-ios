import NyxDesignSystem
import NyxFoundation
import NyxL10n
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureAttachmentViewer
@testable import NyxDomain

/// The viewer's view model (`docs/protocols/attachments.md`, "On the device"): it finds its item in
/// the conversation and follows it, opens a video's player as soon as the video can be opened,
/// once, leaves an image to the image loader, downloads on request, and closes the player when it
/// goes. nyx-android's `AttachmentViewerViewModelTest`, case for case.
///
/// The messages stay open as Android's `MutableStateFlow` does, so a test waits for the state a
/// value makes rather than for the view model's jobs; Android's `onCleared()` is `clear()`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
final class AttachmentViewerViewModelTests {
  private typealias Fixture = AttachmentViewerFixture

  private let fixture = AttachmentViewerFixture()

  /// The view model on screen, once the conversation has answered.
  private func shownViewModel(
    conversationId: String = Fixture.conversationId, attachmentId: String = Fixture.attachmentId
  ) async -> AttachmentViewerViewModel {
    let viewModel = fixture.makeViewModel(
      conversationId: conversationId, attachmentId: attachmentId)
    viewModel.onAppear()
    #expect(await waitUntil { !viewModel.state.isLoading })
    return viewModel
  }

  @Test("should show the image it was opened on without opening a player")
  func showsImage() async {
    fixture.givenConversation([Fixture.message(Fixture.attachment(.image, .available))])
    let viewModel = await shownViewModel()

    let state = viewModel.state
    #expect(!state.isLoading)
    #expect(state.item?.id == Fixture.attachmentId)
    #expect(state.item?.kind == .image)
    #expect(state.item?.actions.contains(.open) == true)
    #expect(state.player == nil)
    #expect(fixture.playback.opened.isEmpty)
  }

  @Test("should open and play a video as soon as it can be opened")
  func opensVideo() async {
    fixture.givenConversation([
      Fixture.message(
        Fixture.attachment(.video, .downloading, mediaType: "video/mp4", transferred: 400))
    ])
    let viewModel = await shownViewModel()

    let state = viewModel.state
    let player = fixture.mediaPlayers.first
    #expect(fixture.mediaPlayers.count == 1)
    #expect(state.player === player)
    #expect(player?.count(.prepare) == 1)
    #expect(player?.count(.play) == 1)
    #expect(state.playback?.attachmentId == Fixture.attachmentId)
    #expect(
      fixture.playback.calls == [.openPlayer(attachmentId: Fixture.attachmentId, kind: .video)])
  }

  @Test("should keep the one player while the video's download finishes under it")
  func keepsPlayerThroughDownload() async {
    fixture.givenConversation([
      Fixture.message(
        Fixture.attachment(.video, .downloading, mediaType: "video/mp4", transferred: 400))
    ])
    let viewModel = await shownViewModel()

    fixture.messages.value = [
      Fixture.message(Fixture.attachment(.video, .available, mediaType: "video/mp4"))
    ]
    #expect(await waitUntil { viewModel.state.item?.state == .available })

    #expect(fixture.playback.opened.count == 1)
    #expect(viewModel.state.player === fixture.mediaPlayers.first)
  }

  @Test("should wait with a remote video and open it once the download starts")
  func opensOnceDownloadStarts() async {
    fixture.givenConversation([
      Fixture.message(Fixture.attachment(.video, .remote, mediaType: "video/mp4"))
    ])
    let viewModel = await shownViewModel()
    #expect(viewModel.state.player == nil)
    #expect(viewModel.state.item?.actions.contains(.download) == true)

    fixture.messages.value = [
      Fixture.message(
        Fixture.attachment(.video, .downloading, mediaType: "video/mp4", transferred: 10))
    ]

    #expect(await waitUntil { viewModel.state.player != nil })
    #expect(viewModel.state.player === fixture.mediaPlayers.first)
  }

  @Test(
    "should open no second player on the download's next progress after the player failed, and leave the start to a tap"
  )
  func noSecondPlayerAfterFailure() async throws {
    // Given - a video playing progressively while it downloads
    fixture.givenConversation([
      Fixture.message(
        Fixture.attachment(.video, .downloading, mediaType: "video/mp4", transferred: 400))
    ])
    let viewModel = await shownViewModel()
    let player = try #require(fixture.mediaPlayers.first)
    #expect(viewModel.state.player === player)

    // When - the player fails (a stall, a codec the device lacks), then more bytes land
    player.listener?.onPlayerError("AVError(-11829)")
    #expect(viewModel.state.player == nil, "the failed player leaves the state with the control")
    fixture.messages.value = [
      Fixture.message(
        Fixture.attachment(.video, .downloading, mediaType: "video/mp4", transferred: 800))
    ]
    #expect(await waitUntil { viewModel.state.item?.progress == 0.8 })

    // Then - closed once, and nothing reopened behind the user's back
    #expect(fixture.playback.closed == [player.player])
    #expect(fixture.playback.opened.count == 1)
    #expect(viewModel.state.player == nil)
    #expect(viewModel.state.playback == nil)

    // When - the user taps play
    viewModel.onTogglePlayback()

    // Then - a fresh player, from the tap
    let second = try #require(fixture.mediaPlayers.last)
    #expect(fixture.mediaPlayers.count == 2)
    #expect(viewModel.state.player === second)
    #expect(second.count(.prepare) == 1)
    #expect(second.count(.play) == 1)
  }

  @Test("should hand a remote item to the download job on request")
  func downloadsOnRequest() async {
    fixture.givenConversation([Fixture.message(Fixture.attachment(.image, .remote))])
    let viewModel = await shownViewModel()

    viewModel.onDownload()

    #expect(await waitUntil { !self.fixture.downloadAttachment.calls.isEmpty })
    #expect(
      fixture.downloadAttachment.calls == [
        DownloadAttachmentParams(attachmentId: Fixture.attachmentId)
      ])
  }

  @Test("should download nothing for an item that is already here")
  func downloadsNothingHere() async {
    fixture.givenConversation([Fixture.message(Fixture.attachment(.image, .available))])
    let viewModel = await shownViewModel()

    viewModel.onDownload()

    #expect(viewModel.runningJobCount == 1)
    #expect(fixture.downloadAttachment.calls.isEmpty)
  }

  @Test("should toggle the video's playback from the control")
  func togglesPlayback() async throws {
    fixture.givenConversation([
      Fixture.message(Fixture.attachment(.video, .available, mediaType: "video/mp4"))
    ])
    let viewModel = await shownViewModel()
    let player = try #require(fixture.mediaPlayers.first)
    player.playbackState = .ready
    player.isPlaying = true

    viewModel.onTogglePlayback()

    #expect(player.count(.pause) == 1)
  }

  @Test("should empty the screen and close the player when the message is deleted under it")
  func emptiesOnDelete() async throws {
    fixture.givenConversation([
      Fixture.message(Fixture.attachment(.video, .available, mediaType: "video/mp4"))
    ])
    let viewModel = await shownViewModel()
    let player = try #require(fixture.mediaPlayers.first)

    fixture.messages.value = []

    #expect(await waitUntil { viewModel.state.isMissing })
    #expect(viewModel.state.playback == nil)
    #expect(fixture.playback.closed == [player.player])
  }

  @Test("should report a missing item once the conversation has answered")
  func reportsMissing() async {
    fixture.givenConversation([
      Fixture.message(Fixture.attachment(.image, .available, id: "another"))
    ])
    let viewModel = await shownViewModel()

    #expect(viewModel.state.isMissing)
  }

  @Test("should map our own item as ours")
  func mapsOwnItem() async throws {
    fixture.givenConversation([
      Fixture.message(Fixture.attachment(.image, .uploaded), senderId: Fixture.ownDid)
    ])
    let viewModel = await shownViewModel()

    let item = try #require(viewModel.state.item)
    #expect(item.isOwn)
    #expect(item.actions.contains(.open))
  }

  @Test("should load nothing without its ids")
  func loadsNothingWithoutIds() async {
    let viewModel = await shownViewModel(conversationId: "", attachmentId: "")

    #expect(viewModel.state.isMissing)
    #expect(fixture.holdingAttachmentCalls.isEmpty)
  }

  @Test("should close the player when it is cleared")
  func closesOnClear() async throws {
    fixture.givenConversation([
      Fixture.message(Fixture.attachment(.video, .available, mediaType: "video/mp4"))
    ])
    let viewModel = await shownViewModel()
    let player = try #require(fixture.mediaPlayers.first)

    viewModel.clear()

    #expect(fixture.playback.closed == [player.player])
  }

  // MARK: Export (docs/protocols/attachments.md, "On the device")

  @Test("should save the item on screen through the document picker from the bottom bar")
  func savesFromTheBottomBar() async throws {
    let save = SaveDocument(fileName: "photo.jpg", mediaType: "image/jpeg")
    fixture.exportAttachment.stub(
      .offered(options: ExportOptions(actions: [.share, .save], warning: .none, save: save)))
    fixture.givenConversation([Fixture.message(Fixture.attachment(.image, .available))])
    let viewModel = await shownViewModel()
    let item = try #require(viewModel.state.item)
    #expect(item.actions.contains(.export))

    viewModel.onSave()

    #expect(await waitUntil { viewModel.attachmentExport.state.launch != nil })
    #expect(fixture.exportAttachment.calls == [.options(attachmentId: Fixture.attachmentId)])
    #expect(
      viewModel.attachmentExport.state.launch
        == .save(
          ExportSaveRequest(
            attachmentId: item.id, mediaType: "image/jpeg", fileName: "photo.jpg")))
  }

  @Test("should copy the item on screen for the share sheet")
  func sharesFromTheBottomBar() async {
    fixture.exportAttachment.stub(
      .offered(options: ExportOptions(actions: [.share], warning: .none)))
    fixture.givenConversation([Fixture.message(Fixture.attachment(.image, .available))])
    let viewModel = await shownViewModel()
    viewModel.attachmentExport.onScreenActive(true)

    viewModel.onShare()

    #expect(
      await waitUntil {
        self.fixture.exportAttachment.calls.contains(
          .deliver(attachmentId: Fixture.attachmentId, action: .share))
      })
  }

  // nyx-android's `AttachmentViewerScreen` blurs the viewer behind the export confirmation, and
  // only then.
  @Test("should blur the viewer behind the export confirmation, and not before one shows")
  func blursBehindTheExportConfirmation() async throws {
    fixture.exportAttachment.stub(
      .offered(options: ExportOptions(actions: [.share], warning: .otherApp)))
    fixture.givenConversation([Fixture.message(Fixture.attachment(.image, .available))])
    let viewModel = await shownViewModel()
    #expect(!viewModel.attachmentExport.state.isModalVisible)

    viewModel.onShare()

    #expect(await waitUntil { viewModel.attachmentExport.state.confirmation != nil })
    #expect(viewModel.attachmentExport.state.isModalVisible)
  }

  @Test("should hand the reply to the chat and ask the host to show it")
  func handsTheReplyToTheChat() async {
    fixture.givenConversation([Fixture.message(Fixture.attachment(.image, .available))])
    let viewModel = await shownViewModel()

    viewModel.onReplyClick()

    #expect(
      fixture.chatRequests.pending
        == ViewerChatRequest(
          conversationId: Fixture.conversationId, messageId: "message-1", action: .reply))
  }

  @Test("should offer the quick reactions as the chat does, not in Note to self or a whistle")
  func offersReactions() async {
    let message = Fixture.message(Fixture.attachment(.image, .available))
    for (type, offered) in [
      (ConversationType.direct, true), (.group, true), (.noteToSelf, false), (.whistle, false),
    ] {
      fixture.givenConversation([message], type: type)
      let viewModel = await shownViewModel()
      #expect(viewModel.state.message?.canReact == offered)
    }
  }

  @Test("should offer nothing that tells the other side while the chat is not set up")
  func offersNoActionsWhileNotSetUp() async {
    fixture.chatSetups.set([Fixture.conversationId])
    fixture.givenConversation([Fixture.message(Fixture.attachment(.image, .available))])
    let viewModel = await shownViewModel()

    #expect(await waitUntil { viewModel.state.message?.canReact == false })
    #expect(viewModel.state.message?.canReply == false)
    #expect(viewModel.state.message?.canDeleteForEveryone == false)
    #expect(viewModel.state.message?.canDelete == true)
  }

  @Test("should stop the video before it lists all media")
  func stopsTheVideoForAllMedia() async throws {
    fixture.givenConversation([
      Fixture.message(Fixture.attachment(.video, .available, mediaType: "video/mp4"))
    ])
    let viewModel = await shownViewModel()
    let player = try #require(fixture.mediaPlayers.first)

    viewModel.onAllMedia()

    #expect(fixture.playback.closed == [player.player])
  }

  @Test("should delete the message from the viewer, and close it once the message is gone")
  func deletesInTheViewer() async {
    fixture.givenConversation([Fixture.message(Fixture.attachment(.image, .available))])
    let viewModel = await shownViewModel()
    #expect(viewModel.state.message?.canDelete == true)

    viewModel.onDeleteClick()
    #expect(viewModel.state.sheet == .delete)
    viewModel.onDeleteForMe()

    #expect(viewModel.state.sheet == nil)
    #expect(fixture.chatRequests.pending == nil)
    #expect(
      await waitUntil {
        fixture.messageDeletion.calls == [
          .deleteForMe(conversationId: Fixture.conversationId, messageIds: ["message-1"])
        ]
      })
  }

  @Test("should name the sender and the time of the message the item is in")
  func namesTheSenderAndTheTime() async {
    fixture.givenConversation([Fixture.message(Fixture.attachment(.image, .available))])
    let viewModel = await shownViewModel()

    let message = viewModel.state.message
    #expect(message?.sender == "Alice Johnson")
    #expect(message?.sentAt == 1_000)
    #expect(message?.details[Fixture.attachmentId]?.width == 1600)
  }

  @Test("should offer no export in a whistle thread, and ask for none")
  func noExportInWhistle() async throws {
    fixture.givenConversation(
      [Fixture.message(Fixture.attachment(.image, .available))], type: .whistle)
    let viewModel = await shownViewModel()

    #expect(viewModel.state.item?.actions.contains(.export) == false)
    viewModel.onShare()

    #expect(viewModel.runningJobCount == 1)
    #expect(fixture.exportAttachment.calls.isEmpty)
    #expect(viewModel.attachmentExport.state.menu == nil)
  }

  @Test("should offer no export for an item not here, nor for our own that failed to send")
  func noExportForPendingOrFailed() async {
    fixture.givenConversation([
      Fixture.message(Fixture.attachment(.video, .downloading, mediaType: "video/mp4"))
    ])
    #expect(await shownViewModel().state.item?.actions.contains(.export) == false)

    fixture.givenConversation([
      Fixture.message(Fixture.attachment(.image, .failed), senderId: Fixture.ownDid)
    ])
    #expect(await shownViewModel().state.item?.actions.contains(.export) == false)
  }

  @Test("should offer the export menu for our own item once it is encrypted, as Save and Share")
  func exportForOwnSentItem() async {
    for state in [TransferState.encrypted, .uploading, .uploaded] {
      fixture.givenConversation([
        Fixture.message(Fixture.attachment(.image, state), senderId: Fixture.ownDid)
      ])
      #expect(await shownViewModel().state.item?.actions.contains(.export) == true, "\(state)")
    }
  }

  @Test("back leaves the screen")
  func backLeaves() async {
    let viewModel = fixture.makeViewModel(conversationId: "", attachmentId: "")
    let events = StreamLog(viewModel.events)

    viewModel.navigateBack()

    #expect(await events.waitFor(count: 1))
    #expect(events.elements == [.navigateBack])
  }

  // MARK: Paging through the message's items (docs/protocols/attachments.md, "On the device")

  /// An album's items, in order: `(id, kind, state)`.
  private func albumMessage(
    _ items: [(String, AttachmentKind, TransferState)], id: String = "message-1",
    transferred: Int64 = 0
  ) -> Message {
    Fixture.message(
      items.enumerated().map { index, item in
        Fixture.attachment(
          item.1, item.2,
          mediaType: item.1 == .video
            ? "video/mp4" : item.1 == .file ? "application/pdf" : "image/jpeg",
          transferred: item.2 == .downloading ? transferred : 0, id: item.0, index: index)
      }, id: id)
  }

  @Test("should page over the pictures and videos of its own message, starting at the tapped one")
  func pagesOverItsOwnMessage() async {
    let album = albumMessage([
      ("a", .image, .available), ("b", .video, .remote), ("doc", .file, .available),
      ("c", .image, .available),
    ])
    var other = Fixture.message(
      Fixture.attachment(.image, .available, id: "elsewhere"), senderId: Fixture.peerDid)
    other.id = "message-2"
    fixture.givenConversation([other, album])

    let viewModel = await shownViewModel(attachmentId: "b")

    let state = viewModel.state
    #expect(state.items.map(\.id) == ["a", "b", "c"])
    #expect(state.index == 1)
    #expect(state.item?.id == "b")
  }

  @Test(
    "should make the settled page the item on screen, and take the export and the download from it"
  )
  func settledPageIsTheItem() async throws {
    fixture.exportAttachment.stub(
      .offered(
        options: ExportOptions(
          actions: [.save], warning: .none,
          save: SaveDocument(fileName: "c.jpg", mediaType: "image/jpeg"))))
    fixture.givenConversation([
      albumMessage([("a", .image, .available), ("b", .image, .remote), ("c", .image, .available)])
    ])
    let viewModel = await shownViewModel(attachmentId: "a")

    viewModel.onPageSelected(2)
    viewModel.onSave()
    #expect(await waitUntil { viewModel.attachmentExport.state.launch != nil })
    #expect(
      viewModel.attachmentExport.state.launch
        == .save(ExportSaveRequest(attachmentId: "c", mediaType: "image/jpeg", fileName: "c.jpg")))

    viewModel.onPageSelected(1)
    viewModel.onDownload()

    #expect(await waitUntil { !self.fixture.downloadAttachment.calls.isEmpty })
    #expect(viewModel.state.index == 1)
    #expect(fixture.downloadAttachment.calls == [DownloadAttachmentParams(attachmentId: "b")])
  }

  @Test("a download with no connection raises the needs-a-connection banner")
  func downloadNeedsConnection() async {
    fixture.downloadAttachment.stub(throwing: RequireConnectionUseCase.needsConnection)
    fixture.givenConversation([Fixture.message(Fixture.attachment(.image, .remote))])
    let viewModel = await shownViewModel()

    viewModel.onDownload()

    #expect(await waitUntil { !self.fixture.errorHandler.errors.isEmpty })
    #expect(
      fixture.errorHandler.errors.map(\.message) == [
        RequireConnectionUseCase.needsConnection.message
      ])
  }

  @Test("should close the player of the page left, and start the video it arrives on")
  func closesTheLeftPlayerAndStartsTheArrived() async throws {
    fixture.givenConversation([
      albumMessage([("a", .video, .available), ("b", .video, .available)])
    ])
    let viewModel = await shownViewModel(attachmentId: "a")
    let first = try #require(fixture.mediaPlayers.first)
    #expect(viewModel.state.player === first)

    viewModel.onPageSelected(1)

    let second = try #require(fixture.mediaPlayers.last)
    #expect(fixture.playback.closed == [first.player])
    #expect(
      fixture.playback.calls.contains(.openPlayer(attachmentId: "b", kind: .video)))
    #expect(fixture.mediaPlayers.count == 2)
    #expect(viewModel.state.player === second)
  }

  @Test("should ignore a page that is not there")
  func ignoresAMissingPage() async {
    fixture.givenConversation([Fixture.message(Fixture.attachment(.image, .available))])
    let viewModel = await shownViewModel()

    viewModel.onPageSelected(5)
    viewModel.onPageSelected(-1)

    #expect(viewModel.state.item?.id == Fixture.attachmentId)
  }

  @Test("should act on the page the screen names, not the one still marked on screen")
  func actsOnTheNamedPage() async {
    fixture.exportAttachment.stub(
      .offered(
        options: ExportOptions(
          actions: [.save], warning: .none,
          save: SaveDocument(fileName: "b.jpg", mediaType: "image/jpeg"))))
    fixture.givenConversation([
      albumMessage([("a", .image, .available), ("b", .image, .available)])
    ])
    let viewModel = await shownViewModel(attachmentId: "a")

    viewModel.onSave(itemId: "b")

    #expect(await waitUntil { viewModel.attachmentExport.state.launch != nil })
    #expect(
      viewModel.attachmentExport.state.launch
        == .save(ExportSaveRequest(attachmentId: "b", mediaType: "image/jpeg", fileName: "b.jpg")))
  }

  @Test("should keep the page when a progress update arrives on it")
  func keepsThePageOnProgress() async {
    fixture.givenConversation([
      albumMessage([("a", .image, .available), ("b", .image, .downloading)], transferred: 100)
    ])
    let viewModel = await shownViewModel(attachmentId: "a")
    viewModel.onPageSelected(1)

    fixture.messages.value = [
      albumMessage([("a", .image, .available), ("b", .image, .downloading)], transferred: 600)
    ]

    #expect(await waitUntil { viewModel.state.items.last?.progress == 0.6 })
    #expect(viewModel.state.index == 1)
    #expect(viewModel.state.item?.id == "b")
  }

  @Test("should offer no export on any page of a whistle thread")
  func noExportOnAnyWhistlePage() async {
    fixture.givenConversation(
      [albumMessage([("a", .image, .available), ("b", .image, .available)])], type: .whistle)
    let viewModel = await shownViewModel(attachmentId: "a")

    #expect(viewModel.state.items.allSatisfy { !$0.actions.contains(.export) })
    viewModel.onPageSelected(1)
    viewModel.onShare(itemId: "b")

    #expect(viewModel.runningJobCount == 1)
    #expect(fixture.exportAttachment.calls.isEmpty)
  }

  @Test("should list a failed item on page two next to a download on page one")
  func listsAFailedPageNextToADownload() async {
    fixture.givenConversation([
      albumMessage([("a", .image, .downloading), ("b", .image, .corrupt)], transferred: 100)
    ])
    let viewModel = await shownViewModel(attachmentId: "a")

    let items = viewModel.state.items
    #expect(items.map(\.id) == ["a", "b"])
    #expect(items[1].status?.isTerminal == true)
    #expect(items[0].status?.isTerminal != true)
  }

  @Test("should start a video on every arrival at its page")
  func startsAVideoOnEveryArrival() async throws {
    fixture.givenConversation([
      albumMessage([("a", .video, .available), ("b", .video, .available)])
    ])
    let viewModel = await shownViewModel(attachmentId: "a")

    viewModel.onPageSelected(1)
    viewModel.onPageSelected(0)

    // Each page's video started on arrival, as the first did on the screen's
    #expect(fixture.mediaPlayers.count == 3)
    #expect(viewModel.state.item?.id == "a")
  }

  // iOS's own

  @Test("should start once, however often the screen appears")
  func appearsOnce() async {
    fixture.givenConversation([Fixture.message(Fixture.attachment(.image, .available))])
    let viewModel = await shownViewModel()

    viewModel.onAppear()

    #expect(fixture.holdingAttachmentCalls.count == 1)
  }

  @Test("should stop loading when the item cannot be observed, logging the error's type only")
  func observationFailure() async {
    let logs = RecordingLogSink()
    fixture.messageRepository.stub {
      $0.getMessageHoldingAttachment = { _, _ in
        TestStreams.failing(AppError.databaseError(message: "conversation-1 is gone"))
      }
    }
    let viewModel = BaseViewModel.$testLogSink.withValue(logs) { fixture.makeViewModel() }

    viewModel.onAppear()

    #expect(await waitUntil { !viewModel.state.isLoading })
    #expect(viewModel.state.isMissing)
    #expect(logs.messages(at: .warning) == ["Could not observe the attachment: DatabaseError"])
    #expect(logs.messages.allSatisfy { !$0.contains("conversation-1") })
    #expect(fixture.errorHandler.errors.isEmpty)
  }

  @Test("should say a video that cannot be opened couldn't be opened")
  func unopenableVideo() async {
    fixture.playback.openError = AppError.generalError(message: "no player")
    fixture.givenConversation([
      Fixture.message(Fixture.attachment(.video, .available, mediaType: "video/mp4"))
    ])
    let viewModel = fixture.makeViewModel()
    let messages = StreamLog(viewModel.transientMessages)

    viewModel.onAppear()

    #expect(await messages.waitFor(count: 1))
    #expect(messages.elements == [.attachmentStateUnopenable])
    #expect(viewModel.state.player == nil)
  }
}
