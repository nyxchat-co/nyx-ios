import AVFoundation
import FeatureAttachmentViewer
import FeatureBackup
import FeatureCamera
import FeatureChat
import FeatureChats
import FeatureContacts
import FeatureGroups
import FeatureSettings
import FeatureWhistles
import Foundation
import NyxAttachments
import NyxData
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import SwiftUI

/// The view models of the conversation screens: the chat and its attachment viewer, contacts
/// and groups, and the whistles.
extension AppShell {
  // MARK: - Conversations, contacts and groups

  /// The picker of the conversation a share goes into.
  func shareTargetViewModel(_ entry: BackStackEntry) -> ShareTargetViewModel? {
    sessionScreen(entry) { session in
      ShareTargetViewModel(
        getConversationsUseCase: GetConversationsUseCase(
          messageRepository: session.messageRepository),
        filterShareTargetsUseCase: FilterShareTargetsUseCase(),
        openNoteToSelfUseCase: OpenNoteToSelfUseCase(messageRepository: session.messageRepository),
        shareToChatsUseCase: ShareToChatsUseCase(
          messageRepository: session.messageRepository,
          groupRepository: session.groupRepository,
          classifyPicked: ClassifyPickedAttachmentsUseCase(
            pickedSources: app.pickedSourceInspector),
          sendAttachments: sendAttachments(session),
          pendingShare: app.pendingShareStore,
          spread: session.spreadChats),
        selection: selection(session),
        pendingShare: app.pendingShareStore,
        notifier: notifier,
        observeChatSetup: ObserveChatSetupUseCase(directory: session.chatSetups),
        globalErrorHandler: app.errorHandler)
    }
  }

  private func sendAttachments(_ session: SessionContainer) -> SendAttachmentsUseCase {
    SendAttachmentsUseCase(
      messageRepository: session.messageRepository,
      outgoingAttachments: session.outgoingAttachmentRepository,
      whistleAttachments: session.whistleAttachmentsRepository,
      transfers: app.transferManager,
      requestNotificationPermission: app.requestNotificationPermission)
  }

  func chatViewModel(_ entry: BackStackEntry, conversationId: String) -> ChatViewModel? {
    sessionScreen(entry) { session in
      let messages = session.messageRepository
      let groups = session.groupRepository
      let transfers = app.transferManager
      let recordings = app.voiceRecordingRepository
      let viewModel = ChatViewModel(
        conversationId: conversationId,
        getChatMessagesUseCase: GetChatMessagesUseCase(messageRepository: messages),
        getConversationByIdUseCase: GetConversationByIdUseCase(messageRepository: messages),
        sendMessageUseCase: SendMessageUseCase(messageRepository: messages),
        buildLinkPreviewUseCase: BuildLinkPreviewUseCase(
          setting: app.linkPreviewSettingRepository, source: app.linkPreviewSource,
          network: app.networkConnectivityRepository),
        getIncognitoKeyboardEnabledUseCase: GetIncognitoKeyboardEnabledUseCase(
          repository: app.incognitoKeyboardSettingRepository),
        markMessagesAsReadUseCase: MarkMessagesAsReadUseCase(messageRepository: messages),
        getGroupMembersUseCase: GetGroupMembersUseCase(groupRepository: groups),
        getGroupSendersUseCase: GetGroupSendersUseCase(groupRepository: groups),
        deleteConversationUseCase: deleteConversation(session),
        setConversationMutedUseCase: SetConversationMutedUseCase(messageRepository: messages),
        setConversationBlockedUseCase: SetConversationBlockedUseCase(
          messageRepository: messages, owePeerProfile: session.owePeerProfileUseCase),
        setConversationDraftUseCase: SetConversationDraftUseCase(messageRepository: messages),
        resendMessageUseCase: ResendMessageUseCase(messageRepository: messages),
        closeWhistleUseCase: CloseWhistleUseCase(whistleRepository: session.whistleRepository),
        leaveGroupUseCase: LeaveGroupUseCase(
          groupRepository: groups, flushControlOutbox: session.flushControlOutboxUseCase),
        removeGroupMemberUseCase: RemoveGroupMemberUseCase(groupRepository: groups),
        renameGroupUseCase: session.renameGroupUseCase,
        observeGroupAdminUseCase: ObserveGroupAdminUseCase(groupRepository: groups),
        getGroupsWeWereRemovedFromUseCase: GetGroupsWeWereRemovedFromUseCase(
          groupRepository: groups),
        sendAttachmentsUseCase: sendAttachments(session),
        observeWhistleAttachmentSupportUseCase: ObserveWhistleAttachmentSupportUseCase(
          whistleAttachments: session.whistleAttachmentsRepository),
        hasSentWhistleImageUseCase: HasSentWhistleImageUseCase(
          whistleAttachments: session.whistleAttachmentsRepository),
        classifyPickedAttachmentsUseCase: ClassifyPickedAttachmentsUseCase(
          pickedSources: app.pickedSourceInspector),
        keepCapturedPhotoUseCase: KeepCapturedPhotoUseCase(capturedPhotos: app.capturedFrames),
        discardCapturedPhotoUseCase: DiscardCapturedPhotoUseCase(
          capturedPhotos: app.capturedFrames),
        startCameraVideoUseCase: StartCameraVideoUseCase(cameraVideos: app.cameraVideos),
        keepCameraVideoUseCase: KeepCameraVideoUseCase(cameraVideos: app.cameraVideos),
        discardCameraVideoUseCase: DiscardCameraVideoUseCase(cameraVideos: app.cameraVideos),
        downloadAttachmentUseCase: downloadAttachment(),
        cancelAttachmentSendUseCase: CancelAttachmentSendUseCase(transfers: transfers),
        cancelAttachmentDownloadUseCase: CancelAttachmentDownloadUseCase(transfers: transfers),
        observeAttachmentSendFailuresUseCase: ObserveAttachmentSendFailuresUseCase(
          transfers: transfers),
        observeVoiceRecordingUseCase: ObserveVoiceRecordingUseCase(recordings: recordings),
        startVoiceRecordingUseCase: StartVoiceRecordingUseCase(recordings: recordings),
        stopVoiceRecordingUseCase: StopVoiceRecordingUseCase(recordings: recordings),
        discardVoiceRecordingUseCase: DiscardVoiceRecordingUseCase(recordings: recordings),
        setVoiceRecordingPausedUseCase: SetVoiceRecordingPausedUseCase(recordings: recordings),
        exportAttachmentUseCase: exportAttachment(),
        openAttachmentPlayerUseCase: openAttachmentPlayer(),
        closeAttachmentPlayerUseCase: closeAttachmentPlayer(),
        getPlaybackSpeedUseCase: GetPlaybackSpeedUseCase(repository: app.playbackSpeedRepository),
        setPlaybackSpeedUseCase: SetPlaybackSpeedUseCase(repository: app.playbackSpeedRepository),
        setChatTimerUseCase: session.setChatTimerUseCase,
        editMessageUseCase: session.editMessageUseCase,
        reactions: MessageReactionsViewModel(
          conversationId: conversationId, observeReactionsUseCase: session.observeReactionsUseCase,
          reactToMessageUseCase: session.reactToMessageUseCase,
          usageStore: app.reactionUsageStore, globalErrorHandler: app.errorHandler),
        pins: MessagePinsViewModel(
          conversationId: conversationId, observePinsUseCase: session.observePinsUseCase,
          setPinUseCase: session.setMessagePinUseCase, globalErrorHandler: app.errorHandler),
        reminders: NoteRemindersViewModel(
          setReminderUseCase: SetNoteReminderUseCase(
            reminders: session.noteReminderRepository,
            requestNotificationPermission: app.requestNotificationPermission),
          globalErrorHandler: app.errorHandler),
        scheduleMessageUseCase: ScheduleMessageUseCase(
          messageRepository: messages, scheduled: session.scheduledMessageRepository),
        rescheduleMessageUseCase: RescheduleMessageUseCase(
          scheduled: session.scheduledMessageRepository),
        editScheduledMessageUseCase: EditScheduledMessageUseCase(
          scheduled: session.scheduledMessageRepository),
        sendScheduledNowUseCase: SendScheduledNowUseCase(
          sendDue: app.sendDueScheduledMessagesUseCase),
        cancelScheduledMessageUseCase: CancelScheduledMessageUseCase(
          scheduled: session.scheduledMessageRepository),
        whistleTransport: app.whistleLinks,
        whistleVoiceWarning: app.whistleVoiceWarningRepository,
        setGroupPictureUseCase: SetGroupPictureUseCase(
          controlOutbox: session.controlOutboxRepository,
          flush: session.flushControlOutboxUseCase),
        makeAvatar: { photo in await Task.detached { AvatarMaker().avatar(of: photo) }.value },
        pickStaging: app.pickStaging,
        photoEditor: app.photoEditor,
        observeUpdateRequired: { [unowned app] in app.webSocketRepository.observeUpdateRequired() },
        observeWhistleBusy: { [whistles = session.whistleRepository] in
          whistles.busyRetryAt(conversationId: $0)
        },
        observeOwnPicture: { [account = session.accountStore] in account.observePicture() },
        observeChatSetup: { [setups = ObserveChatSetupUseCase(directory: session.chatSetups)] in
          setups($0)
        },
        globalErrorHandler: app.errorHandler)
      let findContactChat = GetConversationForContactUseCase(messageRepository: messages)
      viewModel.findChatWith = { try? await findContactChat($0) }
      viewModel.observePaymentNotices = { [notices = app.paymentNotices] in notices.observe() }
      viewModel.onDeleteAsked = { [globalModalManager] name in
        globalModalManager.announceDeleteAsked(name: name)
      }
      viewModel.handBackShare = { [store = app.pendingShareStore] in store.offer($0) }
      viewModel.chatAsks = ObserveChatSetupUseCase(directory: session.chatSetups)
      // A share the user just placed here, which waits for this chat (`PendingShareStore`)
      if let shared = app.pendingShareStore.claim(conversationId) {
        viewModel.onSharedIn(shared)
      }
      return viewModel
    }
  }

  /// What the chat of `conversationId` selects and forwards with, one for each chat entry.
  func chatSelection(_ entry: BackStackEntry, conversationId: String) -> ChatSelection? {
    sessionScreen(entry) { session in
      let messages = session.messageRepository
      return ChatSelection(
        conversationId: conversationId, deleteMessages: session.deleteMessagesUseCase,
        getConversations: GetConversationsUseCase(messageRepository: messages),
        forwardMessages: ForwardMessagesUseCase(
          messageRepository: messages, groupRepository: session.groupRepository,
          sendMessage: SendMessageUseCase(messageRepository: messages),
          forwardAttachments: session.forwardAttachmentRepository, transfers: app.transferManager,
          requestNotificationPermission: app.requestNotificationPermission,
          spread: session.spreadChats),
        openNoteToSelf: OpenNoteToSelfUseCase(messageRepository: messages),
        selection: selection(session),
        observeChatSetup: ObserveChatSetupUseCase(directory: session.chatSetups))
    }
  }

  /// The chat's system pickers, staging through the app's pick staging: one for each chat entry,
  /// which keeps each picker's delegate until it reports.
  func attachmentPicking(_ entry: BackStackEntry) -> SystemAttachmentPicking {
    screen(entry) { SystemAttachmentPicking(staging: app.pickStaging) }
  }

  /// The chat mic's grant, the app's one.
  var microphonePermission: SystemMicrophonePermission { app.microphonePermission }

  /// The chat's in-app camera: over the app's one microphone grant, with an `AVCaptureCamera` of
  /// its own each time it opens.
  var chatCamera: ChatCamera {
    ChatCamera(microphone: app.microphonePermission, makeCamera: { AVCaptureCamera() })
  }

  /// What the chat screen draws through other components, as nyx-android's `ChatScreen` draws
  /// them (`ChatWhistleSlots`): the status banner, NyxDesignSystem's `WhistleBanner`; the close
  /// confirmation, its `CloseWhistleConfirmationModal`, answering `chat` as
  /// `chatCloseWhistleConfirmation(_:)` says; and the in-app camera over `chat`, drawn with
  /// `chatCameraInputs(_:)`.
  func chatScreenSlots(
    _ chat: some ChatSlotHandling,
    contactInfo: (@MainActor (_ onDismiss: @escaping () -> Void) -> AnyView)? = nil
  ) -> ChatScreenSlots {
    let camera = chatCamera
    let inputs = chatCameraInputs(chat)
    let closeWhistle = chatCloseWhistleConfirmation(chat)
    return ChatScreenSlots(
      statusBanner: { message, _, action in
        ChatWhistleSlots.bannerView(
          ChatWhistleSlots.banner(message: message), action: action)
      },
      closeWhistleConfirmation: { ChatWhistleSlots.closeConfirmationView(closeWhistle) },
      camera: { camera.screen(inputs()) },
      photoEditor: { [unowned self] image, isSaving, onDone, onClose in
        AnyView(
          PhotoEditorScreen(
            image: image, isAppLocked: isAppLocked, isSaving: isSaving, onDone: onDone,
            onClose: onClose))
      },
      contactInfo: contactInfo)
  }

  /// The contact sheet of the chat `conversationId`, over the session; nil while it is not open.
  func contactInfoSlot(_ entry: BackStackEntry, conversationId: String)
    -> (@MainActor (_ onDismiss: @escaping () -> Void) -> AnyView)?
  {
    guard
      let viewModel = sessionScreen(
        entry,
        { session in
          ContactInfoViewModel(
            conversationId: conversationId,
            getContactSecurity: GetContactSecurityUseCase(
              verification: session.contactVerificationRepository),
            confirmDigitsMatch: ConfirmDigitsMatchUseCase(
              verification: session.contactVerificationRepository),
            clearVerification: ClearContactVerificationUseCase(
              verification: session.contactVerificationRepository),
            setNickname: SetContactNicknameUseCase(contactRepository: session.contactRepository),
            setPicture: SetContactPictureUseCase(contactRepository: session.contactRepository),
            makeAvatar: { photo in
              await Task.detached { AvatarMaker().avatar(of: photo) }.value
            },
            getPictureSharing: GetContactPictureSharingUseCase(
              messages: session.messageRepository, users: app.userRepository),
            setPictureSharing: SetContactPictureSharingUseCase(
              controlOutbox: session.controlOutboxRepository,
              flush: session.flushControlOutboxUseCase))
        })
    else { return nil }
    return { onDismiss in
      AnyView(ContactInfoSheet(viewModel: viewModel, onDismiss: onDismiss))
    }
  }

  /// The sheet of a verification link opened from outside, over the screen on top; nil while the
  /// session is not open, so a link that arrives under the lock waits in its store untouched.
  func verifyLinkViewModel(_ entry: BackStackEntry) -> VerifyLinkViewModel? {
    sessionScreen(entry) { session in
      let verification = session.contactVerificationRepository
      return VerifyLinkViewModel(
        store: app.pendingVerifyLinkStore,
        resolveVerifyLink: ResolveVerifyLinkUseCase(verification: verification),
        confirmVerifyLink: ConfirmVerifyLinkUseCase(verification: verification),
        isLocked: { [authentication = app.authenticationStateManager] in authentication.isLocked })
    }
  }

  /// Where the chat's close-whistle confirmation sends its answers: Close to `chat`'s
  /// `onCloseWhistleConfirmed()`, the dismissals to its `onCloseWhistleDismissed()`.
  func chatCloseWhistleConfirmation(
    _ chat: some ChatCloseWhistleHandling
  ) -> ChatWhistleSlots.CloseConfirmation {
    ChatWhistleSlots.closeConfirmation(for: chat)
  }

  /// What the chat's camera slot draws the camera over `chat` with, read each time it draws it:
  /// whether the app is locked, so the lock closes it, and whether the conversation takes videos,
  /// as they are then.
  func chatCameraInputs(_ chat: some ChatCameraHandling) -> @MainActor () -> ChatCamera.Inputs {
    let camera = chatCamera
    return { [unowned self] in camera.inputs(for: chat, isAppLocked: isAppLocked) }
  }

  // MARK: - The attachment viewer

  /// The viewer of the item `attachmentId` of `conversationId`, over the session's messages.
  func attachmentViewerViewModel(
    _ entry: BackStackEntry, conversationId: String, attachmentId: String,
    origin: AttachmentViewerOrigin
  ) -> AttachmentViewerViewModel? {
    sessionScreen(entry) { session in
      attachmentViewerViewModel(
        conversationId: conversationId, attachmentId: attachmentId, origin: origin,
        messages: session.messageRepository, openViewOnce: session.openViewOnceUseCase,
        consumeViewOnce: session.consumeViewOnceUseCase,
        deleteMessages: session.deleteMessagesUseCase, chatSetups: session.chatSetups)
    }
  }

  /// The forward picker the viewer of `conversationId` draws: the chat's own, over its selection.
  func viewerForwardSheet(_ entry: BackStackEntry, conversationId: String) -> ViewerForwardSheet? {
    guard let selection = chatSelection(entry, conversationId: conversationId) else { return nil }
    return { conversation, message, onDismiss, onForwarded in
      selection.forwardSheet(
        conversationId: conversation, messageId: message, onDismiss: onDismiss,
        onForwarded: onForwarded)
    }
  }

  /// The chat's quick reactions the viewer of `conversationId` draws, and its full picker.
  func viewerReactions(_ entry: BackStackEntry, conversationId: String) -> ChatViewerReactions? {
    sessionScreen(entry) { session in
      ChatViewerReactions(
        reactions: MessageReactionsViewModel(
          conversationId: conversationId, observeReactionsUseCase: session.observeReactionsUseCase,
          reactToMessageUseCase: session.reactToMessageUseCase,
          usageStore: app.reactionUsageStore, globalErrorHandler: app.errorHandler))
    }
  }

  /// The viewer's view model over `messages`, and over the app's one transfer manager, export
  /// repository and playback repository, the chat's own: its video plays through the one
  /// `AttachmentPlayers`, which the app lock empties, and its view model closes the player as it
  /// is cleared. `makeMediaPlayer` drives each player it opens, `AVAttachmentMediaPlayer` outside
  /// tests.
  func attachmentViewerViewModel(
    conversationId: String, attachmentId: String, origin: AttachmentViewerOrigin,
    messages: any MessageRepository,
    openViewOnce: any UseCase<String, Bool>, consumeViewOnce: any UseCase<String, Void>,
    deleteMessages: DeleteMessagesUseCase, chatSetups: any ChatSetupDirectory,
    makeMediaPlayer: @escaping @MainActor (AVPlayer) -> any AttachmentMediaPlayer = {
      AVAttachmentMediaPlayer(player: $0)
    }
  ) -> AttachmentViewerViewModel {
    AttachmentViewerViewModel(
      conversationId: conversationId,
      attachmentId: attachmentId,
      origin: origin,
      getChatMessagesUseCase: GetChatMessagesUseCase(messageRepository: messages),
      getConversationByIdUseCase: GetConversationByIdUseCase(messageRepository: messages),
      downloadAttachmentUseCase: downloadAttachment(),
      exportAttachmentUseCase: exportAttachment(),
      openAttachmentPlayerUseCase: openAttachmentPlayer(),
      closeAttachmentPlayerUseCase: closeAttachmentPlayer(),
      openViewOnceUseCase: openViewOnce,
      consumeViewOnceUseCase: consumeViewOnce,
      deleteMessagesUseCase: deleteMessages,
      observeChatSetup: ObserveChatSetupUseCase(directory: chatSetups),
      makeMediaPlayer: makeMediaPlayer,
      chatRequests: viewerChatRequests,
      globalErrorHandler: app.errorHandler)
  }

  /// The media screen of `conversationId`, over the session's messages and its media queries.
  func conversationMediaViewModel(_ entry: BackStackEntry, conversationId: String)
    -> ConversationMediaViewModel?
  {
    sessionScreen(entry) { session in
      let transfers = app.transferManager
      return ConversationMediaViewModel(
        conversationId: conversationId,
        getConversationByIdUseCase: GetConversationByIdUseCase(
          messageRepository: session.messageRepository),
        observeConversationMediaUseCase: ObserveConversationMediaUseCase(
          repository: session.conversationMediaRepository),
        downloadAttachmentUseCase: downloadAttachment(),
        cancelAttachmentDownloadUseCase: CancelAttachmentDownloadUseCase(transfers: transfers),
        exportAttachmentUseCase: exportAttachment(),
        globalErrorHandler: app.errorHandler)
    }
  }

  /// A download of a received item, over the app's one transfer manager.
  private func downloadAttachment() -> DownloadAttachmentUseCase {
    DownloadAttachmentUseCase(
      transfers: app.transferManager,
      requestNotificationPermission: app.requestNotificationPermission,
      requireConnection: app.requireConnection)
  }

  /// The export menu's copies, over the app's one export repository.
  private func exportAttachment() -> ExportAttachmentUseCase {
    ExportAttachmentUseCase(exports: app.attachmentExportRepository)
  }

  /// The players of voice notes and videos, over the app's one playback repository.
  private func openAttachmentPlayer() -> OpenAttachmentPlayerUseCase {
    OpenAttachmentPlayerUseCase(playback: app.attachmentPlaybackRepository)
  }

  /// The close of a player the open made, over the same playback repository.
  private func closeAttachmentPlayer() -> CloseAttachmentPlayerUseCase {
    CloseAttachmentPlayerUseCase(playback: app.attachmentPlaybackRepository)
  }

  func newContactViewModel(_ entry: BackStackEntry) -> NewContactViewModel? {
    sessionScreen(entry) { session in
      let contacts = session.contactRepository
      return NewContactViewModel(
        getAllContactsGroupedUseCase: GetAllContactsGroupedUseCase(contactRepository: contacts),
        toggleContactSelectionUseCase: ToggleContactSelectionUseCase(contactRepository: contacts),
        getSelectedContactsUseCase: GetSelectedContactsUseCase(contactRepository: contacts),
        startChatWithSelectedContactsUseCase: StartChatWithSelectedContactsUseCase(
          contactRepository: contacts, messageRepository: session.messageRepository),
        globalErrorHandler: app.errorHandler)
    }
  }

  func qrScanViewModel(_ entry: BackStackEntry) -> QrScanViewModel? {
    sessionScreen(entry, makeQrScanViewModel)
  }

  /// The copy of the Scan tab's logic that runs the flow of a link the user said Add to, with no
  /// camera, for the host over every screen. Keyed to the bottom entry, which lives as long as
  /// the session.
  func inviteLinkFlowViewModel(_ entry: BackStackEntry) -> QrScanViewModel? {
    sessionScreen(entry, makeQrScanViewModel)
  }

  private func makeQrScanViewModel(_ session: SessionContainer) -> QrScanViewModel {
    let qrScan = app.qrScanRepository
    let invites = session.inviteRepository
    return QrScanViewModel(
      checkCameraHardwareUseCase: CheckCameraHardwareUseCase(qrScanRepository: qrScan),
      getCameraPermissionStateUseCase: GetCameraPermissionStateUseCase(qrScanRepository: qrScan),
      requestCameraPermissionUseCase: RequestCameraPermissionUseCase(qrScanRepository: qrScan),
      startQrScanningUseCase: StartQrScanningUseCase(qrScanRepository: qrScan),
      stopQrScanningUseCase: StopQrScanningUseCase(qrScanRepository: qrScan),
      validateConnectionCodeUseCase: ValidateConnectionCodeUseCase(qrScanRepository: qrScan),
      sendAuthMessageUseCase: SendAuthMessageUseCase(inviteRepository: invites),
      sendInviteMessageUseCase: SendInviteMessageUseCase(
        inviteRepository: invites, newContactRings: session.newContactHooks),
      takeInviteCodeUseCase: TakeInviteCodeUseCase(inviteRepository: invites),
      wordCode: WordCode(words: Bip39Wordlist.english),
      unpaidCodes: app.unpaidCodeStore,
      generatePairwiseDidUseCase: GeneratePairwiseDidUseCase(
        naviaRepository: app.naviaRepository),
      getUserProfileUseCase: GetUserProfileUseCase(userRepository: app.userRepository),
      observeWebSocketConnectionUseCase: ObserveWebSocketConnectionUseCase(
        webSocketRepository: app.webSocketRepository, anonymity: app.maximumAnonymity),
      awaitInviteConnection: awaitInviteConnection(),
      getServerDidUseCase: GetServerDidUseCase(mediatorDidRepository: app.mediatorDidRepository),
      createConversationUseCase: CreateConversationUseCase(
        messageRepository: session.messageRepository),
      deleteConversationUseCase: deleteConversation(session),
      getMediatorServiceEndpointUseCase: GetMediatorServiceEndpointUseCase(
        mediatorEndpointRepository: app.mediatorEndpointRepository),
      linkConfirmation: inviteConfirmation,
      prepareScanVerificationUseCase: PrepareScanVerificationUseCase(
        verification: session.contactVerificationRepository),
      recogniseCodeUseCase: RecogniseCodeUseCase(
        verification: session.contactVerificationRepository, inviteRepository: invites),
      confirmInPersonUseCase: ConfirmInPersonUseCase(
        verification: session.contactVerificationRepository,
        flushControlOutbox: session.flushControlOutboxUseCase),
      showContactExists: { [globalModalManager] id, name, verify in
        globalModalManager.showContactExistsModal(
          conversationId: id, contactName: name, verifyInPerson: verify)
      },
      onNeedsSubscription: { [app] in
        guard await app.subscription.status().isGated else { return false }
        app.openPaywall(.contact)
        return true
      },
      mediatorDid: app.mediatorDID,
      canSendFrom: { [mailboxes = session.mailboxFlows, webSockets = app.webSocketRepository] did in
        await mailboxes.usesOwnLink(did) || webSockets.isConnected
      },
      discardDid: { [closer = session.mailboxCloser] did in
        await closer.closeMailbox(ourDid: did, peerDids: [])
      },
      codeRelay: session.codeRelay,
      globalErrorHandler: app.errorHandler)
  }

  private func awaitInviteConnection() -> AwaitInviteConnectionUseCase {
    AwaitInviteConnectionUseCase(
      observeConnection: ObserveWebSocketConnectionUseCase(
        webSocketRepository: app.webSocketRepository, anonymity: app.maximumAnonymity),
      routes: app.mediatorRouteRepository, network: app.networkConnectivityRepository,
      observeIsLocked: { [auth = app.authenticationStateManager] in auth.observeIsLocked() })
  }

  func qrGenerateViewModel(_ entry: BackStackEntry) -> QrGenerateViewModel? {
    sessionScreen(entry) { session in
      QrGenerateViewModel(
        generateInviteQrCodeWithRetryUseCase: GenerateInviteQrCodeWithRetryUseCase(
          inviteRepository: session.inviteRepository, qrCodeRenderer: app.qrCodeRenderer,
          requireConnection: app.requireConnection, relay: session.codeRelay),
        getUserProfileUseCase: GetUserProfileUseCase(userRepository: app.userRepository),
        observeWebSocketConnectionUseCase: ObserveWebSocketConnectionUseCase(
          webSocketRepository: app.webSocketRepository, anonymity: app.maximumAnonymity),
        awaitInviteConnection: awaitInviteConnection(),
        qrErrorProvider: app.qrErrorProvider,
        markInviteExportedUseCase: MarkInviteExportedUseCase(
          inviteRepository: session.inviteRepository),
        createInviteCodeUseCase: CreateInviteCodeUseCase(
          inviteRepository: session.inviteRepository, relay: session.codeRelay),
        revokeInviteCodeUseCase: RevokeInviteCodeUseCase(
          inviteRepository: session.inviteRepository),
        mailboxMode: { [anonymity = app.maximumAnonymity] in anonymity.isOn },
        knownFree: { [subscription = app.subscription] in await subscription.status().isKnownFree },
        knownFreeChanges: { [subscription = app.subscription] in subscription.changes() },
        globalErrorHandler: app.errorHandler)
    }
  }

  func qrCodeCamera(_ entry: BackStackEntry) -> AVQrCodeCamera {
    screen(entry) { AVQrCodeCamera() }
  }

  /// Opens the dialog that names a new group, named `name` to start with; its member picker then
  /// starts with our contacts among the members of `sameMembersAs`. A new group needs a subscription
  /// while the mediator enforces payment.
  func createGroup(name: String = "", sameMembersAs: String? = nil) {
    Task {
      await PaywallGate(subscription: container.subscription).pass(
        proceed: {
          globalModalManager.showCreateGroupModal(name: name, sameMembersAs: sameMembersAs)
        },
        paywall: { container.openPaywall(.group) })
    }
  }

  func groupMembersViewModel(
    _ entry: BackStackEntry, groupId: String, sameMembersAs: String? = nil
  ) -> GroupMembersViewModel? {
    sessionScreen(entry) { session in
      GroupMembersViewModel(
        groupId: groupId,
        sameMembersAs: sameMembersAs,
        getGroupMembersUseCase: GetGroupMembersUseCase(groupRepository: session.groupRepository),
        getConversationsUseCase: GetConversationsUseCase(
          messageRepository: session.messageRepository),
        getGroupInviteStandingUseCase: GetGroupInviteStandingUseCase(
          groupRepository: session.groupRepository),
        sendGroupInviteUseCase: SendGroupInviteUseCase(
          groupRepository: session.groupRepository, requireConnection: app.requireConnection,
          relay: session.codeRelay),
        savedState: screen(entry) { GroupMembersSavedState() },
        globalErrorHandler: app.errorHandler, spread: session.spreadChats)
    }
  }

  // MARK: - Whistles

  func orgDirectoryViewModel(_ entry: BackStackEntry) -> OrgDirectoryViewModel {
    screen(entry) {
      OrgDirectoryViewModel(
        observeOrgDirectoryUseCase: ObserveOrgDirectoryUseCase(
          orgDirectoryRepository: app.orgDirectoryRepository),
        refreshOrgDirectoryUseCase: RefreshOrgDirectoryUseCase(
          orgDirectoryRepository: app.orgDirectoryRepository),
        globalErrorHandler: app.errorHandler)
    }
  }

  func orgDetailViewModel(_ entry: BackStackEntry, orgId: String) -> OrgDetailViewModel {
    screen(entry) {
      OrgDetailViewModel(
        orgId: orgId,
        observeOrgDirectoryUseCase: ObserveOrgDirectoryUseCase(
          orgDirectoryRepository: app.orgDirectoryRepository),
        refreshOrgDirectoryUseCase: RefreshOrgDirectoryUseCase(
          orgDirectoryRepository: app.orgDirectoryRepository),
        globalErrorHandler: app.errorHandler)
    }
  }

  func startWhistleViewModel(_ entry: BackStackEntry, orgId: String) -> StartWhistleViewModel? {
    sessionScreen(entry) { session in
      StartWhistleViewModel(
        orgId: orgId,
        observeOrgDirectoryUseCase: ObserveOrgDirectoryUseCase(
          orgDirectoryRepository: app.orgDirectoryRepository),
        refreshOrgDirectoryUseCase: RefreshOrgDirectoryUseCase(
          orgDirectoryRepository: app.orgDirectoryRepository),
        openWhistleUseCase: OpenWhistleUseCase(whistleRepository: session.whistleRepository),
        observeUpdateRequired: { [unowned app] in app.webSocketRepository.observeUpdateRequired() },
        globalErrorHandler: app.errorHandler)
    }
  }
}
