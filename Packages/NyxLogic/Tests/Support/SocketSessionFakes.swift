import NyxDomain
import NyxFoundation

// The collaborators of `WebSocketInitializer` that NyxDomainTests and NyxDataTests share: the
// initializer's own tests drive it over a fake socket, and the data layer's pipeline tests over
// the real `WebSocketManager`.

/// What a `WebSocketInitializer` takes beside its socket, real over the fakes of this module, where
/// nyx-android's tests of the initializer and of the inbound pipeline mock them: the
/// authentication state, the nine message handlers, the features announcer, and, over the
/// initializer's socket, the four sweeps (`sweeps(over:)`).
///
/// The authentication state is the real `AuthenticationStateManager`, signed out until `signIn()`.
/// Its PIN raises no permission dialog, and at a session's end it takes down `sessionSocket`, a
/// socket of its own, so the initializer's socket records the initializer's calls alone. Its
/// notification permission prompter is `permissionPrompter`, the one the initializer reads the
/// grants of. The receipt handler and the whistle handler share `deferredReceipts`, as they share
/// the singleton in the app.
public final class SocketSessionFakes: Sendable {
  /// The sweeps of one socket.
  public struct Sweeps: Sendable {
    public let retryFailedMessages: RetryFailedMessagesUseCase
    public let retryPendingGroupFrames: RetryPendingGroupFramesUseCase
    public let flushControlOutbox: FlushControlOutboxUseCase
    public let resumeUnconfirmedInviteAccepts: ResumeUnconfirmedInviteAcceptsUseCase
    public let readvertiseReceiveDids: ReadvertiseReceiveDidsUseCase
  }

  public let messages = FakeMessageRepository()
  public let groups = FakeGroupRepository()
  public let invites = FakeInviteRepository()
  public let whistles = FakeWhistleRepository()
  public let whistleSession = FakeWhistleSession()
  public let contacts = FakeContactRepository()
  public let routing = FakeMediatorRoutingRepository()
  public let whistleAttachments = FakeWhistleAttachmentsRepository()
  public let incomingAttachments = FakeIncomingAttachmentRepository()
  public let attachmentTransfers = FakeAttachmentTransferRepository()
  public let visibility = FakeAppVisibility()
  public let notifier = RecordingIncomingNotifier()
  public let receipts = RecordingDeliveredReceiptQueue()
  public let pendingFrames = RecordingPendingGroupFrames()
  public let invitationPrompter = RecordingInvitationPrompter()
  public let naviaRepository = FakeNaviaRepository()
  public let sessionSocket = FakeWebSocketRepository()
  public let pushRegistration = FakePushRegistrationRepository()
  public let notificationAccess = FakeNotificationAccessRepository()
  public let permissionPrompter = RecordingNotificationPermissionPrompter()
  public let notificationsClearer = RecordingIncomingNotificationsClearer()
  public let keyGate = KeyGate(log: RecordingLogSink().log(.keys))
  public let databaseLock = RecordingDatabaseLock()
  public let deferredReceipts = DeferredReceipts()
  public let ratchetSessions = FakeRatchetSessions()
  public let controlOutbox = FakeControlOutboxRepository()
  public let messageControl = FakeMessageControlRepository()
  public let messageDeletion = FakeMessageDeletionRepository()
  public let contactVerification = FakeContactVerificationRepository()

  public let authStateManager: AuthenticationStateManager

  public let invitationHandler: IncomingInvitationHandler
  public let chatMessageHandler: IncomingChatMessageHandler
  public let groupMessageHandler: IncomingGroupMessageHandler
  public let whistleMessageHandler: IncomingWhistleMessageHandler
  public let deliveredReceiptHandler: IncomingDeliveredReceiptHandler
  public let attachmentMessageHandler: IncomingAttachmentMessageHandler
  public let fetchStatusHandler: IncomingFetchStatusHandler
  public let controlFrameHandler: IncomingControlFrameHandler

  public init() {
    notificationAccess.requestNeeded = false

    let sessionSocket = sessionSocket
    let disconnect = DisconnectWebSocketUseCase(
      webSocketRepository: sessionSocket, receipts: receipts)
    let removePushRegistration = RemovePushRegistrationUseCase(repository: pushRegistration)
    let attachmentTransfers = attachmentTransfers
    authStateManager = AuthenticationStateManager(
      naviaInitializer: NaviaInitializer(naviaRepository: naviaRepository),
      disconnectWebSocketUseCase: { disconnect },
      removePushRegistration: { removePushRegistration },
      requestNotificationPermission: RequestNotificationPermissionUseCase(
        accessRepository: notificationAccess, pushAllowed: { true },
        prompter: permissionPrompter),
      clearIncomingNotifications: ClearIncomingNotificationsUseCase(clearer: notificationsClearer),
      appLockCleanups: { [] },
      attachmentTransfers: { attachmentTransfers },
      keyGate: keyGate, databaseLock: databaseLock, ticket: FakeSessionTicket())

    invitationHandler = IncomingInvitationHandler(
      processIncomingInvitationUseCase: ProcessIncomingInvitationUseCase(
        inviteRepository: invites),
      processInviteAcceptUseCase: ProcessInviteAcceptUseCase(
        messageRepository: messages, contactRepository: contacts,
        contactVerification: contactVerification),
      inviteRepository: invites, invitationPrompter: invitationPrompter,
      incomingNotifier: notifier,
      flushControlOutbox: FlushControlOutboxUseCase(repository: controlOutbox))
    chatMessageHandler = IncomingChatMessageHandler(
      messageRepository: messages, groupRepository: groups, incomingNotifier: notifier,
      receipts: receipts, pendingFrames: pendingFrames)
    groupMessageHandler = IncomingGroupMessageHandler(
      groupRepository: groups, pendingFrames: pendingFrames, messageDeletion: messageDeletion)
    let deliveredReceiptHandler = IncomingDeliveredReceiptHandler(
      messageRepository: messages, groupRepository: groups, deferredReceipts: deferredReceipts)
    self.deliveredReceiptHandler = deliveredReceiptHandler
    whistleMessageHandler = IncomingWhistleMessageHandler(
      whistleRepository: whistles, deliveredReceiptHandler: deliveredReceiptHandler,
      incomingNotifier: notifier)
    attachmentMessageHandler = IncomingAttachmentMessageHandler(
      messageRepository: messages, groupRepository: groups,
      incomingAttachments: incomingAttachments, transfers: attachmentTransfers,
      incomingNotifier: notifier, receipts: receipts, pendingFrames: pendingFrames)
    fetchStatusHandler = IncomingFetchStatusHandler(
      messageRepository: messages, incomingAttachments: incomingAttachments)
    controlFrameHandler = IncomingControlFrameHandler(
      sender: ControlFrameSender(messageRepository: messages, groupRepository: groups),
      repository: messageControl, verification: contactVerification, deletion: messageDeletion,
      messages: messages, clock: SystemClock())
  }

  /// The sweeps an authenticated connection of `socket` runs, over this instance's fakes.
  public func sweeps(over socket: any WebSocketRepository) -> Sweeps {
    Sweeps(
      retryFailedMessages: RetryFailedMessagesUseCase(
        messageRepository: messages,
        resendMessageUseCase: ResendMessageUseCase(messageRepository: messages),
        webSocketRepository: socket,
        transfers: attachmentTransfers,
        visibility: visibility, isolated: NoIsolatedMailboxes()),
      retryPendingGroupFrames: RetryPendingGroupFramesUseCase(
        groupRepository: groups, webSocketRepository: socket),
      flushControlOutbox: FlushControlOutboxUseCase(repository: controlOutbox),
      resumeUnconfirmedInviteAccepts: ResumeUnconfirmedInviteAcceptsUseCase(
        inviteRepository: invites),
      readvertiseReceiveDids: ReadvertiseReceiveDidsUseCase(
        inviteRepository: invites,
        mediatorRoutingRepository: routing,
        webSocketRepository: socket,
        pushRegistration: pushRegistration,
        mailboxRegistry: FakeMailboxRegistry()))
  }

  /// Opens a session as a returning user does: setup is completed, then the PIN is entered and
  /// its unlock loads the keys.
  public func signIn() async throws {
    authStateManager.setSetupCompletedState(true)
    keyGate.load(.testKeys())
    try await authStateManager.onLoginSuccess()
  }

  /// Logs the user out (`AuthenticationStateManager.onLogout()`).
  ///
  /// - Throws: `CancellationError` only, as the logout does.
  public func signOut() async throws {
    try await authStateManager.onLogout()
  }
}
