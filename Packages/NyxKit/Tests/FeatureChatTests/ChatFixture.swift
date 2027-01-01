import Foundation
import NyxDesignSystem
import NyxFoundation
import NyxL10n
import NyxProtocol
import NyxTestSupport
import Observation
import Testing

@testable import FeatureChat
@testable import NyxDomain

/// What a `ChatViewModel` takes, stubbed as nyx-android's `ChatViewModelTest` stubs its mocks in
/// `setup`: a direct conversation with Alice Johnson and no messages, empty member tables, nobody
/// who created the group, no group we were removed from, nothing stored for any peer, no failed
/// attachment message and no recording. Android's mocked `ExportAttachmentUseCase` and player use
/// cases are the real ones over `exports` and `playback`, and each player the view model opens is
/// driven through a `FakeAttachmentMediaPlayer` (`mediaPlayers`). The picks' copies are handed
/// back to `pickStaging` (iOS's own).
///
/// Every stream answers anew on each call and ends after its values, so `advanceUntilIdle` sees
/// the view model settle, as Android's `flowOf` completes. A test that needs a source that stays
/// open hands its own stream to the stub, and waits on the state rather than on the jobs.
@MainActor
final class ChatFixture {
  nonisolated static let conversationId = "test_conversation_123"
  /// Our pairwise DID in the conversation: what we send under.
  nonisolated static let ownDid = "did:peer:2.Ez6LSpSelf"
  nonisolated static let otherDid = "did:peer:2.Ez6LSpAlice"
  /// Our DID inside a group is a different pairwise DID from the one-to-one one.
  nonisolated static let ownGroupDid = "did:peer:2.Ez6LSpSelfInGroup"
  nonisolated static let peerGroupDid = "did:peer:2.Ez6LSpMarkInGroup"
  /// A member who left the group: still a sender of old messages, no longer a member.
  nonisolated static let leftGroupDid = "did:peer:2.Ez6LSpCarolLeftGroup"
  /// An attachment item and the message it belongs to, for the tile actions.
  nonisolated static let attachmentId = "item_1"
  nonisolated static let attachmentMessageId = "attachment_message_1"

  let messageRepository = FakeMessageRepository()
  let groupRepository = FakeGroupRepository()
  let whistleRepository = FakeWhistleRepository()
  let whistleTransport = FakeWhistleTransport()
  let whistleAttachments = FakeWhistleAttachmentsRepository()
  let scheduledMessages = FakeScheduledMessageRepository()
  let capturedPhotos = FakeCapturedPhotoRepository()
  let photoEditor = FakePhotoEditorRepository()
  let cameraVideos = FakeCameraVideoRepository()
  let errorHandler = RecordingErrorHandler()
  let exports = FakeAttachmentExportRepository()
  let playback = FakeAttachmentPlaybackRepository()
  let pickStaging = RecordingPickStaging()

  /// The time the scheduled sends are held to: a message may be scheduled for any time after it.
  let scheduleClock = FixedClock(now: 1_000)

  /// The lines the view model logs, in order.
  let logSink = RecordingLogSink()

  /// The players the view model drove, one per item it opened, in order.
  private(set) var mediaPlayers: [FakeAttachmentMediaPlayer] = []

  /// What the view model's timers sleep on, set before it is built; a real clock otherwise.
  var clock: any Clock<Duration> = ContinuousClock()

  /// Where the whistle voice-note warning is remembered, set before the view model is built; none
  /// by default, which never warns.
  var whistleVoiceWarning: (any WhistleVoiceWarningRepository)?

  let getConversationById = StubUseCase<String, AsyncThrowingStream<Conversation?, any Error>>(
    answer: { _ in TestStreams.of(ChatFixture.testConversation()) })
  let sendMessage = StubUseCase<SendMessageParams, Message>(answer: { params in
    ChatFixture.testMessage(params.content)
  })
  let buildLinkPreview = StubUseCase<BuildLinkPreviewUseCase.Params, LinkPreview?>(nil)
  let getIncognitoKeyboardEnabled = StubNoParamsSyncUseCase(false)
  let markMessagesAsRead = StubUseCase<MarkMessagesAsReadParams, Void>(())
  let sendAttachments = StubUseCase<SendAttachmentsParams, Message>(answer: { _ in
    ChatFixture.testMessage("")
  })
  let classifyPickedAttachments = StubUseCase<ClassifyPickedAttachmentsParams, ClassifiedPicks>(
    ClassifiedPicks(items: [], tooLarge: [], tooLong: []))
  let startCameraVideo = StubNoParamsUseCase<CameraVideoTarget?>(nil)
  let keepCameraVideo = StubUseCase<String, KeptCameraVideo?>(nil)
  let downloadAttachment = StubUseCase<DownloadAttachmentParams, Bool>(true)
  let cancelAttachmentSend = StubUseCase<String, Bool>(true)
  let cancelAttachmentDownload = StubUseCase<String, Bool>(true)
  let observeAttachmentSendFailures = StubNoParamsSyncUseCase<
    AsyncStream<[String: AttachmentSendFailure]>
  >(answer: {
    AsyncStream {
      $0.yield([:])
      $0.finish()
    }
  })
  let observeVoiceRecording = StubNoParamsSyncUseCase<AsyncStream<VoiceRecordingState>>(answer: {
    AsyncStream { $0.finish() }
  })
  let startVoiceRecording = StubNoParamsUseCase<VoiceRecordingStart>(.started)
  let stopVoiceRecording = StubNoParamsUseCase<VoiceRecordingResult>(.failed(reason: .notRecording))
  let discardVoiceRecording = StubNoParamsSyncUseCase<Void>(())
  let setVoiceRecordingPaused = StubUseCase<Bool, Void>(())
  let getPlaybackSpeed = StubNoParamsSyncUseCase<Float?>(nil)
  let setPlaybackSpeed = StubSyncUseCase<Float, Void>(())
  let setChatTimer = StubUseCase<SetChatTimerParams, TimerChange>(.changed)
  let editMessage = StubUseCase<EditMessageParams, EditOutcome>(.edited)
  let reactToMessage = StubUseCase<ReactToMessageParams, ReactionOutcome>(.set)
  let reactionRepository = FakeMessageReactionRepository()
  let setMessagePin = StubUseCase<SetMessagePinParams, PinOutcome>(.pinned)
  let setNoteReminder = StubUseCase<SetNoteReminderParams, NoteReminderOutcome>(.done)
  let pinRepository = FakeMessagePinRepository()

  /// What the mediator's ask for a newer build says, in order, once the view model follows it: the
  /// stream the next view model is built with. Empty, the stream says nothing and ends.
  var updateRequiredValues: [UpdateRequired?] = []

  /// Whether the chat is set up on this device, as the next view model is told it: held open, so a
  /// test can change it. Nil says nothing and ends.
  var chatSetup:
    (stream: AsyncStream<ChatSetup?>, continuation: AsyncStream<ChatSetup?>.Continuation)?

  init() {
    messageRepository.stub {
      $0.getMessageWindow = { _, _ in TestStreams.of(MessageWindow(messages: [], hasOlder: false)) }
    }
    // Empty for one-to-one chats; the view model subscribes regardless of conversation type
    groupRepository.stub {
      $0.getGroupMembers = { _ in TestStreams.of([]) }
      $0.getGroupSenders = { _ in TestStreams.of([]) }
      $0.observeGroupAdmin = { _ in TestStreams.of(GroupAdmin()) }
      $0.getGroupsWeWereRemovedFrom = { TestStreams.of([]) }
    }
  }

  /// The conversation the stubs answer with from now on, each call a stream of it alone.
  func stubConversation(_ conversation: Conversation?) {
    getConversationById.stub(answer: { _ in TestStreams.of(conversation) })
  }

  /// The use case the view model reads its messages through, over `messageRepository`.
  var getChatMessages: GetChatMessagesUseCase {
    GetChatMessagesUseCase(messageRepository: messageRepository)
  }

  /// The windows the view model asked the repository for, in order: the limit of each.
  var windowLimits: [Int] {
    messageRepository.calls.compactMap {
      if case .getMessageWindow(_, let limit) = $0 { return limit }
      return nil
    }
  }

  /// The messages the stubs answer with from now on, each call a stream of them alone, whatever
  /// the limit and with nothing older.
  func stubMessages(_ messages: [Message]) {
    messageRepository.stub {
      $0.getMessageWindow = { _, _ in
        TestStreams.of(MessageWindow(messages: messages, hasOlder: false))
      }
    }
  }

  /// A history of `all`, oldest first, that each call answers the newest `limit` messages of, as
  /// the repository does, with `hasOlder` when more are stored.
  func stubHistory(_ all: [Message]) {
    messageRepository.stub {
      $0.getMessageWindow = { _, limit in
        TestStreams.of(
          MessageWindow(messages: Array(all.suffix(limit)), hasOlder: all.count > limit))
      }
    }
  }

  /// The stored history as the keyset pages a search reads, of the messages `messages` answers
  /// at each call: oldest first, system notices left out, after the given message, as
  /// `MessageStore.getSearchablePage` answers (Android's `stubSearchable`).
  ///
  /// `beforeEachPage` runs before each page is answered, so a case can hold a scan at its page.
  func stubSearchable(
    beforeEachPage: (@Sendable () async -> Void)? = nil,
    _ messages: @escaping @Sendable () -> [Message]
  ) {
    messageRepository.stub {
      $0.getSearchablePage = { _, afterTimestamp, afterId, limit in
        await beforeEachPage?()
        return messages()
          .filter { $0.type != .system }
          .sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
          .filter {
            $0.timestamp > afterTimestamp || ($0.timestamp == afterTimestamp && $0.id > afterId)
          }
          .prefix(limit)
          .map { SearchableMessage(id: $0.id, content: $0.content, timestamp: $0.timestamp) }
      }
    }
  }

  /// The members of the group, each call a stream of them alone.
  func stubGroupMembers(_ members: [GroupMember]) {
    groupRepository.stub { $0.getGroupMembers = { _ in TestStreams.of(members) } }
  }

  /// Whether we created the group: Android's `isGroupCreator.value`, set before the view model is
  /// built.
  func stubIsGroupCreator(_ isCreator: Bool) {
    stubGroupAdmin(GroupAdmin(isUs: isCreator))
  }

  /// Who administers the group, set before the view model is built.
  func stubGroupAdmin(_ admin: GroupAdmin) {
    groupRepository.stub { $0.observeGroupAdmin = { _ in TestStreams.of(admin) } }
  }

  /// A view model over the stubs, not yet on screen.
  func makeViewModel(id: String = ChatFixture.conversationId) -> ChatViewModel {
    // What the view model logs goes to `logSink`, which Android's tests read as `ShadowLog`
    BaseViewModel.$testLogSink.withValue(logSink) { makeLoggedViewModel(id: id) }
  }

  private func makeLoggedViewModel(id: String) -> ChatViewModel {
    ChatViewModel(
      conversationId: id,
      getChatMessagesUseCase: getChatMessages,
      getConversationByIdUseCase: getConversationById,
      sendMessageUseCase: sendMessage,
      buildLinkPreviewUseCase: buildLinkPreview,
      getIncognitoKeyboardEnabledUseCase: getIncognitoKeyboardEnabled,
      markMessagesAsReadUseCase: markMessagesAsRead,
      getGroupMembersUseCase: GetGroupMembersUseCase(groupRepository: groupRepository),
      getGroupSendersUseCase: GetGroupSendersUseCase(groupRepository: groupRepository),
      deleteConversationUseCase: DeleteConversationUseCase(
        messageRepository: messageRepository, groupRepository: groupRepository,
        whistleRepository: whistleRepository, messageDeletion: FakeMessageDeletionRepository(),
        flush: FlushControlOutboxUseCase(repository: FakeControlOutboxRepository()),
        setups: StubChatSetups()),
      setConversationMutedUseCase: SetConversationMutedUseCase(
        messageRepository: messageRepository),
      setConversationBlockedUseCase: SetConversationBlockedUseCase(
        messageRepository: messageRepository),
      setConversationDraftUseCase: SetConversationDraftUseCase(
        messageRepository: messageRepository),
      resendMessageUseCase: ResendMessageUseCase(messageRepository: messageRepository),
      closeWhistleUseCase: CloseWhistleUseCase(whistleRepository: whistleRepository),
      leaveGroupUseCase: LeaveGroupUseCase(
        groupRepository: groupRepository,
        flushControlOutbox: FlushControlOutboxUseCase(repository: FakeControlOutboxRepository())),
      removeGroupMemberUseCase: RemoveGroupMemberUseCase(groupRepository: groupRepository),
      renameGroupUseCase: RenameGroupUseCase(
        controlOutbox: FakeControlOutboxRepository(),
        flush: FlushControlOutboxUseCase(repository: FakeControlOutboxRepository())),
      observeGroupAdminUseCase: ObserveGroupAdminUseCase(groupRepository: groupRepository),
      getGroupsWeWereRemovedFromUseCase: GetGroupsWeWereRemovedFromUseCase(
        groupRepository: groupRepository),
      sendAttachmentsUseCase: sendAttachments,
      observeWhistleAttachmentSupportUseCase: ObserveWhistleAttachmentSupportUseCase(
        whistleAttachments: whistleAttachments),
      hasSentWhistleImageUseCase: HasSentWhistleImageUseCase(
        whistleAttachments: whistleAttachments),
      classifyPickedAttachmentsUseCase: classifyPickedAttachments,
      keepCapturedPhotoUseCase: KeepCapturedPhotoUseCase(capturedPhotos: capturedPhotos),
      discardCapturedPhotoUseCase: DiscardCapturedPhotoUseCase(capturedPhotos: capturedPhotos),
      startCameraVideoUseCase: startCameraVideo,
      keepCameraVideoUseCase: keepCameraVideo,
      discardCameraVideoUseCase: DiscardCameraVideoUseCase(cameraVideos: cameraVideos),
      downloadAttachmentUseCase: downloadAttachment,
      cancelAttachmentSendUseCase: cancelAttachmentSend,
      cancelAttachmentDownloadUseCase: cancelAttachmentDownload,
      observeAttachmentSendFailuresUseCase: observeAttachmentSendFailures,
      observeVoiceRecordingUseCase: observeVoiceRecording,
      startVoiceRecordingUseCase: startVoiceRecording,
      stopVoiceRecordingUseCase: stopVoiceRecording,
      discardVoiceRecordingUseCase: discardVoiceRecording,
      setVoiceRecordingPausedUseCase: setVoiceRecordingPaused,
      exportAttachmentUseCase: ExportAttachmentUseCase(exports: exports),
      openAttachmentPlayerUseCase: OpenAttachmentPlayerUseCase(playback: playback),
      closeAttachmentPlayerUseCase: CloseAttachmentPlayerUseCase(playback: playback),
      getPlaybackSpeedUseCase: getPlaybackSpeed,
      setPlaybackSpeedUseCase: setPlaybackSpeed,
      setChatTimerUseCase: setChatTimer,
      editMessageUseCase: editMessage,
      reactions: MessageReactionsViewModel(
        conversationId: id,
        observeReactionsUseCase: ObserveReactionsUseCase(repository: reactionRepository),
        reactToMessageUseCase: reactToMessage, globalErrorHandler: errorHandler),
      pins: MessagePinsViewModel(
        conversationId: id, observePinsUseCase: ObservePinsUseCase(repository: pinRepository),
        setPinUseCase: setMessagePin, globalErrorHandler: errorHandler),
      reminders: NoteRemindersViewModel(
        setReminderUseCase: setNoteReminder, globalErrorHandler: errorHandler),
      scheduleMessageUseCase: ScheduleMessageUseCase(
        messageRepository: messageRepository, scheduled: scheduledMessages,
        clock: scheduleClock),
      rescheduleMessageUseCase: RescheduleMessageUseCase(
        scheduled: scheduledMessages, clock: scheduleClock),
      editScheduledMessageUseCase: EditScheduledMessageUseCase(scheduled: scheduledMessages),
      sendScheduledNowUseCase: SendScheduledNowUseCase(
        sendDue: SendDueScheduledMessagesUseCase(
          session: FakeSessionUsable(), scheduled: { [scheduledMessages] in scheduledMessages },
          clock: scheduleClock, spread: { _ in })),
      cancelScheduledMessageUseCase: CancelScheduledMessageUseCase(scheduled: scheduledMessages),
      whistleTransport: whistleTransport,
      whistleVoiceWarning: whistleVoiceWarning,
      makeMediaPlayer: { [unowned self] player in
        let driven = FakeAttachmentMediaPlayer(player: player)
        mediaPlayers.append(driven)
        return driven
      },
      pickStaging: pickStaging,
      photoEditor: photoEditor,
      observeUpdateRequired: { [values = updateRequiredValues] in
        AsyncStream { continuation in
          for value in values { continuation.yield(value) }
          continuation.finish()
        }
      },
      observeChatSetup: { [stream = chatSetup?.stream] _ in
        stream ?? AsyncStream { $0.finish() }
      },
      clock: clock,
      globalErrorHandler: errorHandler
    )
  }

  /// A view model whose screen has appeared and settled: Android's `createViewModel()` followed
  /// by `advanceUntilIdle()`.
  func loadedViewModel(id: String = ChatFixture.conversationId) async -> ChatViewModel {
    let viewModel = makeViewModel(id: id)
    viewModel.onAppear()
    // A held-open link stream is the one job of a whistle screen that never ends
    let parked = (whistleTransport.holdsStreamsOpen ? 1 : 0) + (chatSetup == nil ? 0 : 1)
    #expect(await advanceUntilIdle(viewModel, parkedJobs: parked))
    return viewModel
  }

  /// A loaded view model over a whistle in `status`, ACTIVE unless a test asks otherwise.
  /// Whistles are the one conversation type with a message limit.
  func whistleViewModel(status: ConversationStatus = .active) async -> ChatViewModel {
    var whistle = Self.testConversation()
    whistle.name = "Nyx Demo Desk"
    whistle.type = .whistle
    whistle.status = status
    whistle.orgId = "org_demo"
    stubConversation(whistle)
    stubMessages([])
    return await loadedViewModel()
  }

  /// A loaded view model over an ACTIVE group.
  func groupViewModel() async -> ChatViewModel {
    stubConversation(Self.groupConversation())
    stubMessages([])
    return await loadedViewModel()
  }

  /// An ACTIVE group whose member table lists us and Mark Anderson.
  func groupViewModelWithMembers() async -> ChatViewModel {
    stubGroupMembers([
      GroupMember(name: "Current User", groupDid: Self.ownGroupDid),
      GroupMember(name: "Mark Anderson", groupDid: Self.peerGroupDid),
    ])
    return await groupViewModel()
  }

  // MARK: Fixtures

  /// The tile `attachmentId` of `attachmentMessageId` as a bubble hands it to
  /// `ChatViewModel.onAttachmentAction`, in `state`, on our side or the peer's: Android's
  /// `attachmentUi(...)`. Ours is under a message still sending, the peer's under a delivered one.
  nonisolated static func attachmentUi(
    _ state: TransferState, isOwn: Bool, kind: AttachmentKind = .image, canExport: Bool = false
  ) -> AttachmentUi {
    let mediaType =
      switch kind {
      case .image: "image/jpeg"
      case .video: "video/mp4"
      case .voice: "audio/mp4"
      case .file: "application/pdf"
      }
    return NyxDomain.Attachment(
      id: attachmentId, index: 0, kind: kind, mediaType: mediaType, sniffedType: nil,
      filename: nil, size: 1_000, width: 1600, height: 1200, durationMs: 7_400,
      transferState: state, transferredBytes: 0, peerFetchState: nil
    )
    .toAttachmentUi(
      messageId: attachmentMessageId, isOwn: isOwn, messageStatus: isOwn ? .sending : .delivered,
      canExport: canExport)
  }

  nonisolated static func testConversation() -> Conversation {
    let now = Int64(Date().timeIntervalSince1970 * 1_000)
    return Conversation(
      id: conversationId,
      name: nil,
      participants: [
        Participant(
          userId: "user_current", displayName: "Current User", avatarUrl: nil, role: .owner,
          joinedAt: now - 86_400_000, isCurrentUser: true),
        Participant(
          userId: "user_alice", displayName: "Alice Johnson", avatarUrl: nil, role: .member,
          joinedAt: now - 86_400_000, isCurrentUser: false),
      ],
      lastMessage: nil,
      unreadCount: 0,
      isPinned: false,
      createdAt: now - 86_400_000,
      updatedAt: now,
      type: .direct,
      status: .active,
      avatarUrl: nil
    )
  }

  nonisolated static func testMessages() -> [Message] {
    [testMessage("Hello!", timestamp: 1_000), testMessage("How are you?", timestamp: 2_000)]
  }

  nonisolated static func testMessage(
    _ content: String, timestamp: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
  ) -> Message {
    Message(
      id: "msg_\(UUID().uuidString)", conversationId: conversationId, senderId: "user_alice",
      content: content, timestamp: timestamp, status: .delivered, type: .text)
  }

  /// A conversation whose participants carry DIDs, which is what `Message.senderId` actually
  /// holds. The generic fixture uses `user_*` ids, which happen to make the DID and user id mix-up
  /// invisible.
  nonisolated static func didConversation() -> Conversation {
    var conversation = testConversation()
    conversation.participants = [
      Participant(
        userId: ownDid, displayName: "Current User", avatarUrl: nil, role: .owner, joinedAt: 0,
        isCurrentUser: true),
      Participant(
        userId: otherDid, displayName: "Alice Johnson", avatarUrl: nil, role: .member,
        joinedAt: 0, isCurrentUser: false),
    ]
    return conversation
  }

  /// A group whose participants carry per-group pairwise DIDs: a different DID space from the
  /// one-to-one conversation, which is the whole reason `senderId` can only ever be compared
  /// against this conversation's own participant.
  nonisolated static func groupConversation() -> Conversation {
    var conversation = testConversation()
    conversation.name = "Release crew"
    conversation.type = .group
    conversation.participants = [
      Participant(
        userId: ownGroupDid, displayName: "Current User", avatarUrl: nil, role: .owner,
        joinedAt: 0, isCurrentUser: true),
      Participant(
        userId: peerGroupDid, displayName: "Mark Anderson", avatarUrl: nil, role: .member,
        joinedAt: 0, isCurrentUser: false),
    ]
    return conversation
  }

  nonisolated static func didMessage(id: String, senderId: String, status: MessageStatus = .sent)
    -> Message
  {
    Message(
      id: id, conversationId: conversationId, senderId: senderId, content: "Message body",
      timestamp: 1_000, status: status, type: .text)
  }
}

/// Every value `read` gives as the state it reads changes: Android's
/// `uiState.map { ... }.toList(seen)`. Changes made in one turn of the main actor are seen once,
/// as the screen draws them.
@MainActor
final class ObservedValues<Value> {
  private(set) var values: [Value] = []
  private let read: @MainActor () -> Value

  init(_ read: @escaping @MainActor () -> Value) {
    self.read = read
    observe()
  }

  private func observe() {
    let value = withObservationTracking {
      read()
    } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
    values.append(value)
  }
}
