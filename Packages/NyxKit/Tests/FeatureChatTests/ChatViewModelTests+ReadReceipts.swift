import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// The tests of `ChatViewModelTests` on read receipts; retrying a failed message; attachment
/// actions (docs/protocols/attachments.md, "On the device").
extension ChatViewModelTests {
  // MARK: Read receipts
  //
  // Regression cover for a bug that marked the whole conversation READ on open, our own messages
  // included: "is this mine" was decided by comparing `Message.senderId`, a DID, against `User.id`,
  // a local `user_<timestamp>` that matches no DID at all, so the "only theirs" filter kept
  // everything.

  @Test("marks only the other side's messages as read")
  func marksOnlyTheirs() async {
    // Given one message from each side, told apart only by their DIDs
    fixture.stubConversation(ChatFixture.didConversation())
    fixture.stubMessages([
      ChatFixture.didMessage(id: "theirs", senderId: ChatFixture.otherDid, status: .delivered),
      ChatFixture.didMessage(id: "ours", senderId: ChatFixture.ownDid, status: .sent),
    ])

    // When
    _ = await fixture.loadedViewModel()

    // Then
    #expect(fixture.markMessagesAsRead.calls.map(\.messageIds) == [["theirs"]])
    #expect(fixture.markMessagesAsRead.calls.first?.conversationId == conversationId)
  }

  @Test("never marks our own messages as read when every message is ours")
  func neverMarksOurs() async {
    // Given a conversation we have only talked into
    fixture.stubConversation(ChatFixture.didConversation())
    fixture.stubMessages([
      ChatFixture.didMessage(id: "ours_1", senderId: ChatFixture.ownDid, status: .sent),
      ChatFixture.didMessage(id: "ours_2", senderId: ChatFixture.ownDid, status: .sending),
    ])

    // When
    _ = await fixture.loadedViewModel()

    // Then nothing of ours may be touched; a SENT message reading "READ" is the bug
    #expect(fixture.markMessagesAsRead.calls.isEmpty)
  }

  @Test("does not re-mark messages that are already read")
  func noReMark() async {
    // Given their history is read through, and this runs on every value of the stream
    fixture.stubConversation(ChatFixture.didConversation())
    fixture.stubMessages([
      ChatFixture.didMessage(id: "old", senderId: ChatFixture.otherDid, status: .read),
      ChatFixture.didMessage(id: "new", senderId: ChatFixture.otherDid, status: .delivered),
    ])

    // When
    _ = await fixture.loadedViewModel()

    // Then only the one that actually changed
    #expect(fixture.markMessagesAsRead.calls.map(\.messageIds) == [["new"]])
  }

  @Test("a count with no unread message behind it is counted again, naming none")
  func countsAStuckChatAgain() async {
    var conversation = ChatFixture.didConversation()
    conversation.unreadCount = 3
    fixture.stubConversation(conversation)
    fixture.stubMessages([
      ChatFixture.didMessage(id: "old", senderId: ChatFixture.otherDid, status: .read)
    ])

    _ = await fixture.loadedViewModel()

    #expect(fixture.markMessagesAsRead.calls.map(\.messageIds) == [[]])
    #expect(fixture.markMessagesAsRead.calls.map(\.wholeConversation) == [false])
  }

  @Test("marks nothing while our own DID is still unknown")
  func marksNothingWithoutOwnDid() async {
    // Given a group whose participant list has not named us yet
    var withoutUs = ChatFixture.didConversation()
    withoutUs.participants = [
      Participant(
        userId: ChatFixture.otherDid, displayName: "Alice Johnson", avatarUrl: nil, role: .member,
        joinedAt: 0, isCurrentUser: false)
    ]
    fixture.stubConversation(withoutUs)
    fixture.stubMessages([
      ChatFixture.didMessage(id: "unattributable", senderId: ChatFixture.ownDid)
    ])

    // When
    _ = await fixture.loadedViewModel()

    // Then with nothing to compare against, marking nothing beats marking everything
    #expect(fixture.markMessagesAsRead.calls.isEmpty)
  }

  @Test("in a group, marks the peer's message read and leaves our own group-DID message alone")
  func groupMarksPeer() async {
    // Given a group, where our DID is a per-group pairwise DID rather than the one-to-one one
    fixture.stubConversation(ChatFixture.groupConversation())
    fixture.stubMessages([
      ChatFixture.didMessage(id: "peer", senderId: ChatFixture.peerGroupDid, status: .delivered),
      ChatFixture.didMessage(id: "ours", senderId: ChatFixture.ownGroupDid, status: .sent),
    ])

    // When
    _ = await fixture.loadedViewModel()

    // Then only the peer's, and our SENT message keeps its status
    #expect(fixture.markMessagesAsRead.calls.map(\.messageIds) == [["peer"]])
  }

  @Test("in a group, our own group DID is what own-message detection uses")
  func groupOwnDid() async {
    let state = await fixture.groupViewModel().state

    // Then the group DID, not the one-to-one DID and not User.id
    #expect(state.isGroup)
    #expect(state.currentUserDid == ChatFixture.ownGroupDid)
    #expect(isOwnMessage(senderId: ChatFixture.ownGroupDid, currentUserDid: state.currentUserDid))
    #expect(
      !isOwnMessage(senderId: ChatFixture.peerGroupDid, currentUserDid: state.currentUserDid))
  }

  @Test(
    "in a group, a member who left keeps the name on their old messages and leaves the member list"
  )
  func leftMemberName() async {
    // Given Carol left: the member list no longer names her, the group's senders still do
    fixture.stubGroupMembers([
      GroupMember(name: "Current User", groupDid: ChatFixture.ownGroupDid),
      GroupMember(name: "Mark Anderson", groupDid: ChatFixture.peerGroupDid),
    ])
    fixture.groupRepository.stub {
      $0.getGroupSenders = { _ in
        TestStreams.of([
          GroupMember(name: "Current User", groupDid: ChatFixture.ownGroupDid),
          GroupMember(name: "Mark Anderson", groupDid: ChatFixture.peerGroupDid),
          GroupMember(name: "Carol", groupDid: ChatFixture.leftGroupDid),
        ])
      }
    }

    // When
    let state = await fixture.groupViewModel().state

    // Then her messages are still signed with her name, and the member list has two
    #expect(state.senderNameFor(ChatFixture.leftGroupDid) == "Carol")
    #expect(state.members.map(\.groupDid) == [ChatFixture.ownGroupDid, ChatFixture.peerGroupDid])
  }

  // MARK: Retrying a failed message

  @Test("retry re-sends the tapped message")
  func retryResends() async {
    let vm = await fixture.loadedViewModel()

    // When the user taps "tap to retry" on a failed bubble
    vm.onRetryMessage("failed_message_1")
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.messageRepository.calls.contains(.getMessage(messageId: "failed_message_1")))
  }

  @Test("a failed retry is swallowed rather than raised")
  func failedRetrySwallowed() async {
    // Given the resend fails again: the message is not there to resend
    let vm = await fixture.loadedViewModel()

    // When
    vm.onRetryMessage("failed_message_1")
    #expect(await advanceUntilIdle(vm))

    // Then the row keeps rendering the message's own FAILED status, so no error state is set on
    // top of it and the user can simply tap again
    #expect(fixture.messageRepository.calls.contains(.getMessage(messageId: "failed_message_1")))
    #expect(vm.state.error == nil)
    #expect(fixture.errorHandler.errors.isEmpty)
  }

  @Test("no log line of a failed retry carries a DID, Navia's text or a throwable")
  func noLogLineOfAFailedRetry() async {
    // Given the resend fails with Navia text naming the recipient
    fixture.messageRepository.stub { stubs in
      stubs.getMessage = { _ in
        throw TestFailure("Packing error: unknown recipient did:key:zRecipient000")
      }
    }
    let vm = await fixture.loadedViewModel()

    // When
    vm.onRetryMessage("failed_message_1")
    #expect(await advanceUntilIdle(vm))

    // Then it is logged by type only
    let warnings = fixture.logSink.messages(at: .warning)
    #expect(warnings.contains("Retry did not deliver the message: TestFailure"), "\(warnings)")
    #expect(fixture.logSink.messages.allSatisfy { !$0.contains("did:") && !$0.contains("Packing") })
  }

  @Test("retry ignores a blank message id")
  func retryIgnoresBlank() async {
    let vm = await fixture.loadedViewModel()

    vm.onRetryMessage("")
    #expect(await advanceUntilIdle(vm))

    #expect(!resendCalled())
  }

  // MARK: Attachment actions (docs/protocols/attachments.md, "On the device")

  @Test("a long press on a received item raises its export menu with what it offers")
  func longPressRaisesExportMenu() async {
    // Given
    let save = SaveDocument(fileName: "photo.jpg", mediaType: "image/jpeg")
    fixture.exports.stub {
      $0.options = { _ in ExportOptions(actions: [.share, .save], warning: .none, save: save) }
    }
    let vm = await fixture.loadedViewModel()
    let item = ChatFixture.attachmentUi(.available, isOwn: false, canExport: true)

    // When
    vm.onAttachmentAction(item, .export)
    #expect(await advanceUntilIdle(vm))

    // Then
    #expect(
      vm.attachmentExport.state.menu
        == ExportMenuUi(item: item, actions: [.share, .save], warning: .none, save: save))
  }

  @Test("an export refusal is told as a transient message")
  func exportRefusalIsTold() async {
    // Given a photo whose share is refused
    fixture.exports.stub {
      $0.options = { _ in ExportOptions(actions: [.share], warning: .none) }
      $0.deliver = { _, _ in .refused(reason: .failed) }
    }
    let vm = await fixture.loadedViewModel()
    let told = StreamLog(vm.transientMessages)
    vm.onAttachmentAction(
      ChatFixture.attachmentUi(.available, isOwn: false, canExport: true), .export)
    #expect(await advanceUntilIdle(vm))

    // When
    vm.attachmentExport.choose(.share)
    #expect(await advanceUntilIdle(vm))

    // Then
    #expect(await told.waitFor(count: 1))
    #expect(told.elements == [.attachmentExportShareFailed])
  }

  @Test("Download on a tile hands the item to the download job")
  func downloadOnTile() async {
    let vm = await fixture.loadedViewModel()

    vm.onAttachmentAction(ChatFixture.attachmentUi(.remote, isOwn: false), .download)
    #expect(await advanceUntilIdle(vm))

    #expect(
      fixture.downloadAttachment.calls
        == [DownloadAttachmentParams(attachmentId: ChatFixture.attachmentId)])
  }

  @Test("a download the transfer layer refuses raises nothing")
  func refusedDownload() async {
    // Given the item is already here, or gone
    fixture.downloadAttachment.stub(false)
    let vm = await fixture.loadedViewModel()

    vm.onAttachmentAction(ChatFixture.attachmentUi(.remote, isOwn: false), .download)
    #expect(await advanceUntilIdle(vm))

    // Then the tile shows what the row says
    #expect(vm.state.error == nil)
  }

  @Test("a download with no connection raises the needs-a-connection banner")
  func downloadNeedsConnection() async {
    fixture.downloadAttachment.stub(throwing: RequireConnectionUseCase.needsConnection)
    let vm = await fixture.loadedViewModel()

    vm.onAttachmentAction(ChatFixture.attachmentUi(.remote, isOwn: false), .download)
    #expect(await advanceUntilIdle(vm))

    #expect(
      fixture.errorHandler.errors.map(\.message) == [
        RequireConnectionUseCase.needsConnection.message
      ])
  }

  @Test("Cancel on a downloading tile stops its download")
  func cancelDownload() async {
    let vm = await fixture.loadedViewModel()

    vm.onAttachmentAction(ChatFixture.attachmentUi(.downloading, isOwn: false), .cancelDownload)
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.cancelAttachmentDownload.calls == [ChatFixture.attachmentId])
  }

  @Test("a stop the transfer layer refuses raises nothing")
  func refusedStop() async {
    // Given the item settled meanwhile
    fixture.cancelAttachmentDownload.stub(false)
    let vm = await fixture.loadedViewModel()

    vm.onAttachmentAction(ChatFixture.attachmentUi(.downloading, isOwn: false), .cancelDownload)
    #expect(await advanceUntilIdle(vm))

    // Then the tile shows what the row says
    #expect(vm.state.error == nil)
  }

  @Test("the reasons attachment messages failed reach the state as they are recorded")
  func sendFailuresReachState() async {
    // Given the transfer layer's reasons, empty at first
    let (failures, continuation) = AsyncStream.makeStream(of: [String: AttachmentSendFailure].self)
    fixture.observeAttachmentSendFailures.stub(failures)
    continuation.yield([:])
    let vm = fixture.makeViewModel()
    vm.onAppear()
    #expect(await waitUntil { vm.state.isReady })
    #expect(vm.state.attachmentSendFailures.isEmpty)

    // When a send hits the daily limit
    continuation.yield([ChatFixture.attachmentMessageId: .dailyLimit])

    // Then the rows can put the line under that bubble
    #expect(
      await waitUntil {
        vm.state.attachmentSendFailures == [ChatFixture.attachmentMessageId: .dailyLimit]
      })
    continuation.finish()
  }

  @Test("Cancel under our bubble cancels the message's send")
  func cancelSend() async {
    let vm = await fixture.loadedViewModel()

    vm.onAttachmentAction(ChatFixture.attachmentUi(.uploading, isOwn: true), .cancel)
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.cancelAttachmentSend.calls == [ChatFixture.attachmentMessageId])
  }

  @Test("Retry on a failed attachment message re-sends that message")
  func retryAttachmentMessage() async {
    let vm = await fixture.loadedViewModel()

    vm.onAttachmentAction(ChatFixture.attachmentUi(.failed, isOwn: true), .retry)
    #expect(await advanceUntilIdle(vm))

    #expect(
      fixture.messageRepository.calls.contains(
        .getMessage(messageId: ChatFixture.attachmentMessageId)))
  }

  @Test("Open on a picture goes to the viewer of this conversation's item")
  func openGoesToViewer() async {
    let vm = await fixture.loadedViewModel()
    let events = StreamLog(vm.events)

    vm.onAttachmentAction(ChatFixture.attachmentUi(.available, isOwn: false), .open)

    #expect(await events.waitFor(count: 1))
    #expect(
      events.elements == [
        .openAttachmentViewer(
          conversationId: conversationId, attachmentId: ChatFixture.attachmentId)
      ])
  }

  @Test("Media in the chat menu closes the menu and opens the conversation's media screen")
  func mediaOpensTheMediaScreen() async {
    let vm = await fixture.loadedViewModel()
    vm.onMoreOptions()
    #expect(vm.state.showChatMenu)
    let events = StreamLog(vm.events)

    vm.onMediaClicked()

    #expect(!vm.state.showChatMenu)
    #expect(await events.waitFor(count: 1))
    #expect(events.elements == [.openConversationMedia(conversationId: conversationId)])
  }

  @Test("Play on a voice note opens its player, prepares it and plays it")
  func playOpensPreparesPlays() async {
    // Given
    let vm = await fixture.loadedViewModel()

    // When
    vm.onAttachmentAction(ChatFixture.attachmentUi(.available, isOwn: false, kind: .voice), .play)
    #expect(await advanceUntilIdle(vm))

    // Then
    #expect(
      fixture.playback.calls
        == [.openPlayer(attachmentId: ChatFixture.attachmentId, kind: .voice)])
    let player = fixture.mediaPlayers.first
    #expect(player?.count(.prepare) == 1)
    #expect(player?.count(.play) == 1)
    let playback = vm.state.voicePlayback
    #expect(playback?.attachmentId == ChatFixture.attachmentId)
    #expect(playback?.durationMs == 7_400)
  }

  @Test("Play on the voice note that is playing pauses it")
  func playOnPlayingPauses() async {
    // Given playing
    let vm = await fixture.loadedViewModel()
    let voice = ChatFixture.attachmentUi(.available, isOwn: false, kind: .voice)
    vm.onAttachmentAction(voice, .play)
    let player = fixture.mediaPlayers.first
    player?.playbackState = .ready
    player?.isPlaying = true

    // When
    vm.onAttachmentAction(voice, .play)

    // Then
    #expect(player?.count(.pause) == 1)
    #expect(fixture.playback.closed.isEmpty)
  }

  @Test("a second voice note closes the first")
  func secondVoiceNoteClosesFirst() async {
    // Given one playing
    let vm = await fixture.loadedViewModel()
    let voice = ChatFixture.attachmentUi(.available, isOwn: false, kind: .voice)
    vm.onAttachmentAction(voice, .play)

    // When
    var other = voice
    other.id = "other_item"
    vm.onAttachmentAction(other, .play)

    // Then
    #expect(
      fixture.playback.closed.map(ObjectIdentifier.init)
        == fixture.playback.opened.prefix(1).map(ObjectIdentifier.init))
    #expect(fixture.mediaPlayers.count == 2)
    #expect(fixture.mediaPlayers.last?.count(.play) == 1)
    #expect(vm.state.voicePlayback?.attachmentId == "other_item")
  }

  @Test("a voice note that cannot be opened says so once and shows nothing playing")
  func unopenableVoiceNote() async {
    // Given
    fixture.playback.openError = TestFailure("no row")
    let vm = await fixture.loadedViewModel()
    let messages = StreamLog(vm.transientMessages)

    // When
    vm.onAttachmentAction(ChatFixture.attachmentUi(.available, isOwn: false, kind: .voice), .play)
    #expect(await advanceUntilIdle(vm))

    // Then
    #expect(await messages.waitFor(count: 1))
    #expect(messages.elements == [.attachmentStateUnopenable])
    #expect(vm.state.voicePlayback == nil)
  }

  @Test("leaving the chat closes the voice note's player")
  func leavingClosesPlayer() async {
    // Given playing
    let vm = await fixture.loadedViewModel()
    vm.onAttachmentAction(ChatFixture.attachmentUi(.available, isOwn: false, kind: .voice), .play)

    // When
    vm.clear()

    // Then
    #expect(
      fixture.playback.closed.map(ObjectIdentifier.init)
        == fixture.playback.opened.map(ObjectIdentifier.init))
    #expect(fixture.playback.closed.count == 1)
  }
}
