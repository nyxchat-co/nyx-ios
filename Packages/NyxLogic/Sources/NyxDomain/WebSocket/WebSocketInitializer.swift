import NyxFoundation
import os

/// Manages the WebSocket connection from the authentication state, as the Navia initialisation is
/// managed after authentication.
///
/// It is responsible for:
/// - connecting the mediator socket once setup is completed and a PIN has opened the session,
///   with every message handler registered first, and disconnecting it when either ends, at logout
///   or at the close after the app lock, with the handlers removed only after the disconnect
///   (`AuthenticationStateManager`, which opens the `KeyGate` before the session turns
///   authenticated and closes it as the session ends). The socket is dialled only while it is
///   wanted (`mainSocketWanted`): an account whose every receive DID is a mailbox, which speaks on
///   its own link, has nothing to do on it. The session and its links open either way, and
///   `mainSocketDemandChanged()` dials or drops the socket when that changes;
/// - replaying the outbox each time the connection becomes usable;
/// - re-advertising every DID this device receives on, on each usable connection;
/// - bringing this install's push registration up to date on each usable connection, and again on
///   each notification grant while one holds.
///
/// The app builds this at every launch, before any PIN. The message handlers and the post-connect
/// sweeps reach the repositories and through them the encrypted database, whose construction
/// derives its key, so they come through closures, as Android's `dagger.Lazy`, called only when a
/// frame reaches a handler or an authenticated connection starts a sweep, both inside a session.
/// The composition root hands out one instance from each, as Dagger's `Lazy` does. The
/// authentication state, the connect and disconnect use cases, the repository and the
/// notification permission prompter build no key.
///
/// Android starts its observers in `init`; here `start()` does, so building one starts nothing.
/// They run on tasks of their own, Android's `WebSocketScope`, which hold the initializer until
/// `cleanup()` cancels them.
public final class WebSocketInitializer: Sendable {
  static let invitationHandlerId = "invitation_handler"
  static let chatMessageHandlerId = "chat_message_handler"
  static let groupMessageHandlerId = "group_message_handler"
  static let whistleMessageHandlerId = "whistle_message_handler"
  static let deliveredReceiptHandlerId = "delivered_receipt_handler"
  static let attachmentMessageHandlerId = "attachment_message_handler"
  static let fetchStatusHandlerId = "fetch_status_handler"
  static let controlFrameHandlerId = "control_frame_handler"
  static let ratchetInitHandlerId = "ratchet_init_handler"

  /// How long an authenticated connection has to hold before the outbox replays.
  ///
  /// Reconnects flap, and a sweep that starts against a socket which is about to drop again just
  /// burns retry budget on messages that were always going to fail.
  static let outboxSweepDelay: Duration = .milliseconds(2_000)

  /// How long to let an authenticated connection settle before re-advertising every receive DID.
  ///
  /// Shorter than the outbox delay on purpose, so the re-advertise starts before queued traffic
  /// moves, while still collapsing a burst of reconnects into one run. With many receive DIDs, four
  /// in flight at a time, the pass can still be running when the outbox replays.
  static let readvertiseDelay: Duration = .milliseconds(500)

  /// How long to let an authenticated connection settle before the push registration is brought
  /// up to date. After the re-advertise starts, and long enough to collapse a burst of reconnects
  /// into one push frame.
  static let pushRegistrationDelay: Duration = .milliseconds(1_000)

  /// One message handler: the id it is registered under, the name its log lines give it, and
  /// what it runs for each frame.
  private struct MessageHandler: Sendable {
    let id: String
    let name: String
    let handle: @Sendable (String) async throws -> Void
  }

  /// The observers `start()` launches: Android's jobs.
  private enum Job: Sendable, Hashable {
    case authStateCollection
    case outboxSweep
    case mailboxSessions
    case readvertise
    case pushRegistration
    case notificationGrant
  }

  private struct State: Sendable {
    var jobs: [Job: Task<Void, Never>] = [:]
    /// The observers that have not ended yet.
    var running = 0
    /// The notification grants the grant observer has acted on.
    var grantsHandled = 0
    /// True from the whistle links opening with a session until they end.
    var linksOpened = false
  }

  private let authStateManager: AuthenticationStateManager
  private let connectWebSocketUseCase: ConnectWebSocketUseCase
  private let disconnectWebSocketUseCase: DisconnectWebSocketUseCase
  private let webSocketRepository: any WebSocketRepository
  private let retryFailedMessagesUseCase: @Sendable () throws -> RetryFailedMessagesUseCase
  private let retryPendingGroupFramesUseCase: @Sendable () throws -> RetryPendingGroupFramesUseCase
  private let flushControlOutboxUseCase: @Sendable () throws -> FlushControlOutboxUseCase
  /// Asks the issuer for the payment tokens the wallet lacks, once per connection; nil where
  /// nothing is paid.
  private let issuePayTokens: (@Sendable () async -> Void)?
  private let resumeUnconfirmedInviteAcceptsUseCase:
    @Sendable () throws -> ResumeUnconfirmedInviteAcceptsUseCase
  private let readvertiseReceiveDidsUseCase: @Sendable () throws -> ReadvertiseReceiveDidsUseCase
  private let ratchetSessions: @Sendable () throws -> any RatchetSessions
  private let syncPushRegistrationUseCase: @Sendable () throws -> SyncPushRegistrationUseCase
  private let whistleSession: any WhistleSession
  private let notificationPermissionPrompter: any NotificationPermissionPrompter
  private let mainSocketWanted: @Sendable () async -> Bool
  private let clock: any Clock<Duration>
  private let log: NyxLog

  /// The handlers below await their work inline. WebSocketManager applies frames in arrival order
  /// and starts the next one only once every handler has returned, which is what puts a whistle
  /// accept's participant rebind ahead of the `delivered` receipt the gateway sends right after it
  /// (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"). Keep each handler's work
  /// inside its closure so that ordering holds.
  ///
  /// In the order they are registered and removed. Each resolves its handler only when a frame
  /// reaches it.
  private let messageHandlers: [MessageHandler]

  private let state = OSAllocatedUnfairLock(initialState: State())

  public convenience init(
    authStateManager: AuthenticationStateManager,
    connectWebSocketUseCase: ConnectWebSocketUseCase,
    disconnectWebSocketUseCase: DisconnectWebSocketUseCase,
    webSocketRepository: any WebSocketRepository,
    incomingInvitationHandler: @escaping @Sendable () throws -> IncomingInvitationHandler,
    incomingChatMessageHandler: @escaping @Sendable () throws -> IncomingChatMessageHandler,
    incomingGroupMessageHandler: @escaping @Sendable () throws -> IncomingGroupMessageHandler,
    incomingWhistleMessageHandler: @escaping @Sendable () throws -> IncomingWhistleMessageHandler,
    incomingDeliveredReceiptHandler:
      @escaping @Sendable () throws -> IncomingDeliveredReceiptHandler,
    incomingAttachmentMessageHandler:
      @escaping @Sendable () throws -> IncomingAttachmentMessageHandler,
    incomingFetchStatusHandler: @escaping @Sendable () throws -> IncomingFetchStatusHandler,
    incomingControlFrameHandler: @escaping @Sendable () throws -> IncomingControlFrameHandler,
    retryFailedMessagesUseCase: @escaping @Sendable () throws -> RetryFailedMessagesUseCase,
    retryPendingGroupFramesUseCase: @escaping @Sendable () throws -> RetryPendingGroupFramesUseCase,
    flushControlOutboxUseCase: @escaping @Sendable () throws -> FlushControlOutboxUseCase,
    resumeUnconfirmedInviteAcceptsUseCase:
      @escaping @Sendable () throws -> ResumeUnconfirmedInviteAcceptsUseCase,
    readvertiseReceiveDidsUseCase: @escaping @Sendable () throws -> ReadvertiseReceiveDidsUseCase,
    ratchetSessions: @escaping @Sendable () throws -> any RatchetSessions,
    syncPushRegistrationUseCase: @escaping @Sendable () throws -> SyncPushRegistrationUseCase,
    whistleSession: any WhistleSession,
    notificationPermissionPrompter: any NotificationPermissionPrompter,
    issuePayTokens: (@Sendable () async -> Void)? = nil,
    mainSocketWanted: @escaping @Sendable () async -> Bool = { true }
  ) {
    self.init(
      authStateManager: authStateManager,
      connectWebSocketUseCase: connectWebSocketUseCase,
      disconnectWebSocketUseCase: disconnectWebSocketUseCase,
      webSocketRepository: webSocketRepository,
      incomingInvitationHandler: incomingInvitationHandler,
      incomingChatMessageHandler: incomingChatMessageHandler,
      incomingGroupMessageHandler: incomingGroupMessageHandler,
      incomingWhistleMessageHandler: incomingWhistleMessageHandler,
      incomingDeliveredReceiptHandler: incomingDeliveredReceiptHandler,
      incomingAttachmentMessageHandler: incomingAttachmentMessageHandler,
      incomingFetchStatusHandler: incomingFetchStatusHandler,
      incomingControlFrameHandler: incomingControlFrameHandler,
      retryFailedMessagesUseCase: retryFailedMessagesUseCase,
      retryPendingGroupFramesUseCase: retryPendingGroupFramesUseCase,
      flushControlOutboxUseCase: flushControlOutboxUseCase,
      resumeUnconfirmedInviteAcceptsUseCase: resumeUnconfirmedInviteAcceptsUseCase,
      readvertiseReceiveDidsUseCase: readvertiseReceiveDidsUseCase,
      ratchetSessions: ratchetSessions,
      syncPushRegistrationUseCase: syncPushRegistrationUseCase,
      whistleSession: whistleSession,
      notificationPermissionPrompter: notificationPermissionPrompter,
      issuePayTokens: issuePayTokens,
      mainSocketWanted: mainSocketWanted,
      clock: ContinuousClock(),
      log: NyxLog(.websocket)
    )
  }

  init(
    authStateManager: AuthenticationStateManager,
    connectWebSocketUseCase: ConnectWebSocketUseCase,
    disconnectWebSocketUseCase: DisconnectWebSocketUseCase,
    webSocketRepository: any WebSocketRepository,
    incomingInvitationHandler: @escaping @Sendable () throws -> IncomingInvitationHandler,
    incomingChatMessageHandler: @escaping @Sendable () throws -> IncomingChatMessageHandler,
    incomingGroupMessageHandler: @escaping @Sendable () throws -> IncomingGroupMessageHandler,
    incomingWhistleMessageHandler: @escaping @Sendable () throws -> IncomingWhistleMessageHandler,
    incomingDeliveredReceiptHandler:
      @escaping @Sendable () throws -> IncomingDeliveredReceiptHandler,
    incomingAttachmentMessageHandler:
      @escaping @Sendable () throws -> IncomingAttachmentMessageHandler,
    incomingFetchStatusHandler: @escaping @Sendable () throws -> IncomingFetchStatusHandler,
    incomingControlFrameHandler: @escaping @Sendable () throws -> IncomingControlFrameHandler,
    retryFailedMessagesUseCase: @escaping @Sendable () throws -> RetryFailedMessagesUseCase,
    retryPendingGroupFramesUseCase: @escaping @Sendable () throws -> RetryPendingGroupFramesUseCase,
    flushControlOutboxUseCase: @escaping @Sendable () throws -> FlushControlOutboxUseCase,
    resumeUnconfirmedInviteAcceptsUseCase:
      @escaping @Sendable () throws -> ResumeUnconfirmedInviteAcceptsUseCase,
    readvertiseReceiveDidsUseCase: @escaping @Sendable () throws -> ReadvertiseReceiveDidsUseCase,
    ratchetSessions: @escaping @Sendable () throws -> any RatchetSessions,
    syncPushRegistrationUseCase: @escaping @Sendable () throws -> SyncPushRegistrationUseCase,
    whistleSession: any WhistleSession,
    notificationPermissionPrompter: any NotificationPermissionPrompter,
    issuePayTokens: (@Sendable () async -> Void)? = nil,
    mainSocketWanted: @escaping @Sendable () async -> Bool = { true },
    clock: any Clock<Duration>,
    log: NyxLog
  ) {
    self.authStateManager = authStateManager
    self.connectWebSocketUseCase = connectWebSocketUseCase
    self.disconnectWebSocketUseCase = disconnectWebSocketUseCase
    self.webSocketRepository = webSocketRepository
    self.retryFailedMessagesUseCase = retryFailedMessagesUseCase
    self.retryPendingGroupFramesUseCase = retryPendingGroupFramesUseCase
    self.flushControlOutboxUseCase = flushControlOutboxUseCase
    self.issuePayTokens = issuePayTokens
    self.resumeUnconfirmedInviteAcceptsUseCase = resumeUnconfirmedInviteAcceptsUseCase
    self.readvertiseReceiveDidsUseCase = readvertiseReceiveDidsUseCase
    self.ratchetSessions = ratchetSessions
    self.syncPushRegistrationUseCase = syncPushRegistrationUseCase
    self.whistleSession = whistleSession
    self.notificationPermissionPrompter = notificationPermissionPrompter
    self.mainSocketWanted = mainSocketWanted
    self.clock = clock
    self.log = log
    messageHandlers = [
      // Invitations. An INVITE-ACCEPT is applied inline like any other frame, so the peer's chat
      // messages that follow it are routed only once its conversation is ACTIVE and the peer's
      // leftover PENDING rows are gone. An INVITE drives a modal and an AUTH + ACK round trip
      // that stands apart from the order of other frames, so the handler launches that work on a
      // task of its own.
      MessageHandler(id: Self.invitationHandlerId, name: "invitation message") { message in
        try await incomingInvitationHandler().handleMessage(message)
      },
      MessageHandler(id: Self.chatMessageHandlerId, name: "chat message") { message in
        try await incomingChatMessageHandler().handleMessage(message)
      },
      // Group messages (invites, accepts, member updates)
      MessageHandler(id: Self.groupMessageHandlerId, name: "group message") { message in
        _ = try await incomingGroupMessageHandler().handleMessage(message)
      },
      // The whistle handshake (accept, close)
      MessageHandler(id: Self.whistleMessageHandlerId, name: "whistle message") { message in
        try await incomingWhistleMessageHandler().handleMessage(message)
      },
      // Delivery confirmations of our own outbound messages
      MessageHandler(id: Self.deliveredReceiptHandlerId, name: "delivered receipt") { message in
        try await incomingDeliveredReceiptHandler().handleMessage(message)
      },
      // Attachment descriptors. It stores the rows and sends the receipt; the downloads are only
      // enqueued, and run outside the dispatch stage (`docs/protocols/attachments.md`, "On the
      // device").
      MessageHandler(id: Self.attachmentMessageHandlerId, name: "attachment message") { message in
        try await incomingAttachmentMessageHandler().handleMessage(message)
      },
      // A whistle gateway's report on the bytes of what this device sent there
      MessageHandler(id: Self.fetchStatusHandlerId, name: "fetch-status") { message in
        try await incomingFetchStatusHandler().handleMessage(message)
      },
      // The control frames about a chat or a message (`chat-timer`, `reaction`, `message-edit`,
      // `message-delete`, `contact-confirm`), applied inline like the rest.
      MessageHandler(id: Self.controlFrameHandlerId, name: "control frame") { message in
        try await incomingControlFrameHandler().handleMessage(message)
      },
      // The ratchet's own bare message, applied inline so the frames behind it are read with the
      // session it makes
      MessageHandler(id: Self.ratchetInitHandlerId, name: "ratchet init") { message in
        await (try ratchetSessions()).handleInit(message)
      },
    ]
  }

  /// How many of the observers `start()` launched have not ended yet, for tests.
  var runningJobCount: Int { state.withLock { $0.running } }

  /// How many notification grants the grant observer has acted on, for tests.
  var grantsHandled: Int { state.withLock { $0.grantsHandled } }

  /// Starts the observers: Android's `init` block. Each one replaces the one it started before, so
  /// a second call starts them over rather than twice. Call it once from the composition root.
  public func start() {
    // Observe authentication state and manage WebSocket connection
    observeAuthenticationState()
    // Replay anything the user wrote while the connection was down
    observeConnectionForOutboxSweep()
    // Put every DID we receive on back in the mediator's routing table
    observeConnectionForReadvertise()
    // Register, refresh or unregister this install's push wakes
    observeConnectionForPushRegistration()
  }

  // MARK: - The outbox

  /// Replays the outbox each time the connection becomes usable: queued group rosters, the control
  /// frames owed to peers (the chat timers), then messages left in FAILED, with unconfirmed invite accepts resumed alongside them. The accepts
  /// are also retried for as long as the connection holds, each time one goes unconfirmed
  /// (`ResumeUnconfirmedInviteAcceptsUseCase.resumeUntilCancelled()`). Once the outbox has been
  /// replayed, an attachment message whose replay needs a transfer job and that the sweep left for
  /// the foreground is replayed each time the app becomes visible while the connection holds
  /// (`RetryFailedMessagesUseCase.replayDeferredUntilCancelled()`, `docs/protocols/attachments.md`,
  /// "Lifetimes").
  ///
  /// `isConnected` means "the mediator has ACKed our AUTH", which is the first moment a send can
  /// actually land. `collectLatest` plus the settle delay collapses a burst of reconnects into a
  /// single sweep, and cancels every step when the connection changes again, so each connection
  /// gets its own sweep. The two message outboxes
  /// refuse to run twice at once, and the accepts are serialised by the invite repository's
  /// own lock. Every step swallows its own failures, so a step that goes wrong still lets the
  /// others run.
  ///
  /// The accepts run beside the rosters rather than ahead of them: each one waits up to
  /// `AppConstants.WebSocket.sendConfirmTimeout` for the mediator's confirmation, which a device
  /// thawing with a decode backlog can use up, and a roster held back that long is that long of
  /// other members' messages dropped. Nothing orders an accept against the other steps: its
  /// conversation stays hidden until the accept is confirmed, so no queued message can be for it.
  private func observeConnectionForOutboxSweep() {
    let connection = webSocketRepository.observeIsConnected()
    launch(.outboxSweep) { [self] in
      // No repeat to drop: the stream yields only changes, as Android's StateFlow conflates them.
      await collectLatest(connection) { [self] isAuthenticated in
        guard isAuthenticated else { return }
        // Only a cancellation comes out: collectLatest's, or the job's.
        try? await replayOutbox()
      }
    }
  }

  /// One connection's sweep (see `observeConnectionForOutboxSweep()`).
  private func replayOutbox() async throws {
    // Cancelled by collectLatest if the connection changes again first.
    try await clock.sleep(for: Self.outboxSweepDelay)
    log.debug("Connection authenticated - replaying the outbox")
    // A child scope, so collectLatest cancels the accepts with the rest. The accepts keep it open
    // until then, retrying while the connection holds.
    try await withThrowingTaskGroup(of: Void.self) { steps in
      // Unconfirmed accepts at once, since the scanner may already show the chat as live, but
      // beside the rosters: one accept left waiting for its ACK must not hold them back (see
      // above).
      steps.addTask { [resumeUnconfirmedInviteAcceptsUseCase] in
        try Task.checkCancellation()
        try await resumeUnconfirmedInviteAcceptsUseCase().resumeUntilCancelled()
      }
      // Sends what waits for a session each time one is made, for as long as the connection holds,
      // and first tells the peers of a restored install
      steps.addTask { [self] in
        try Task.checkCancellation()
        try await runRatchetUntilCancelled()
      }
      // Rosters go out as early as possible: every missing roster silently drops other members'
      // messages at that member (an unknown group DID routes nowhere, and the frame is ACKed and
      // lost), so each roster that lands ends that loss.
      let retryPendingGroupFrames = try retryPendingGroupFramesUseCase()
      _ = try await retryPendingGroupFrames()
      // The rosters owed to members who are back after a long absence, each when its random delay
      // is over
      steps.addTask {
        try Task.checkCancellation()
        try await retryPendingGroupFrames.sweepWhenDue()
      }
      // The chat timers owed to peers, small frames that settle what a chat's next message is
      // stamped with
      _ = try await flushControlOutboxUseCase().atConnect()
      _ = try await retryFailedMessagesUseCase()()
      // An attachment replay the sweep left for the foreground goes once the app is visible
      // again, while the connection holds
      steps.addTask { [self] in
        try Task.checkCancellation()
        try await replayDeferredUntilCancelled()
      }
      // The payment tokens the wallet lacks, asked for beside everything else: the wait of a
      // renewal must not hold a message back, and the connection ending ends the wait
      if let issuePayTokens {
        steps.addTask {
          try Task.checkCancellation()
          await issuePayTokens()
        }
      }
      // Sends held for an update go out when the mediator takes the build again
      steps.addTask { [self] in
        try Task.checkCancellation()
        try await releaseHeldUntilCancelled()
      }
      try await steps.waitForAll()
    }
  }

  /// The ratchet's work on one connection: the flush of what waits for a session, which sweeps the
  /// sessions that exist and then runs until cancelled, and also replays the queued group control
  /// frames when a session appears; beside it the restore announcement (an `init {restored}` to
  /// every peer this device has no session with), so the flush is subscribed before the first
  /// answer to it can arrive. Every failure stays here: the connection is usable either way.
  private func runRatchetUntilCancelled() async throws {
    do {
      let sessions = try ratchetSessions()
      try await withThrowingTaskGroup(of: Void.self) { work in
        work.addTask { await sessions.announceRestored() }
        work.addTask { [retryPendingGroupFramesUseCase, flushControlOutboxUseCase] in
          await sessions.flushUntilCancelled {
            _ = try? await retryPendingGroupFramesUseCase()()
            // A control frame that found no session waits for this one
            _ = try? await flushControlOutboxUseCase()()
          }
        }
        try await work.waitForAll()
      }
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The type only: an error's message can carry identifiers.
      log.error("Ratchet pass ended: \(errorTypeName(error))")
    }
  }

  /// The sessions of mailboxes, for as long as the session is open (`RatchetSessions`): the two
  /// outboxes' frames that waited for one go on its mailbox's link, which both passes above leave
  /// alone.
  private func readMailboxSessions() {
    do {
      let reading = try ratchetSessions().mailboxSessions {
        [retryPendingGroupFramesUseCase, flushControlOutboxUseCase] pair in
        try? await retryPendingGroupFramesUseCase().fromMailbox(pair.ourDid)
        _ = try? await flushControlOutboxUseCase().sessionReady(pair)
      }
      launch(.mailboxSessions, reading)
    } catch {
      log.error("Sessions of mailboxes not read: \(errorTypeName(error))")
    }
  }

  /// The replays of one connection that its sweep left for the app to be visible
  /// (`RetryFailedMessagesUseCase.replayDeferredUntilCancelled()`, `docs/protocols/attachments.md`,
  /// "Lifetimes"); see `observeConnectionForOutboxSweep()`.
  private func replayDeferredUntilCancelled() async throws {
    do {
      try await retryFailedMessagesUseCase().replayDeferredUntilCancelled()
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The use case already catches per replay; this is the backstop for the sweep. The type
      // only: an error's message can carry identifiers.
      log.error("Deferred outbox replays ended: \(errorTypeName(error))")
    }
  }

  /// The release of the sends held for an update on one connection
  /// (`RetryFailedMessagesUseCase.releaseHeldUntilCancelled()`); see
  /// `observeConnectionForOutboxSweep()`.
  private func releaseHeldUntilCancelled() async throws {
    do {
      try await retryFailedMessagesUseCase().releaseHeldUntilCancelled()
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The use case already catches per pass; this is the backstop for the sweep. The type only:
      // an error's message can carry identifiers.
      log.error("Release of the held sends ended: \(errorTypeName(error))")
    }
  }

  // MARK: - The re-advertise

  /// Re-advertises every DID this device receives on each time the connection becomes usable, and
  /// again each time push comes back while it holds and lists `push/1`
  /// (`ReadvertiseReceiveDidsUseCase.readvertiseUntilCancelled()`).
  ///
  /// The mediator keeps its DID map in its Postgres-backed store, so a route survives a mediator
  /// restart (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"). This
  /// pass is the safety net for the cases that still lose one: a store reset, a mapping rebound to
  /// another account, or an insert that lost a race. A DID the mediator cannot route stops
  /// receiving without a trace: a whistle reply or a chat message is dropped mediator-side and the
  /// conversation simply never updates.
  ///
  /// Runs on a task of its own that outlives any screen, and never propagates a failure: the
  /// connection is usable either way, and a route that could not be restored must not stop the
  /// user from chatting. `collectLatest` cancels an in-flight pass when the connection flaps
  /// again, so a burst of reconnects costs one pass rather than one per reconnect.
  private func observeConnectionForReadvertise() {
    let connection = webSocketRepository.observeIsConnected()
    launch(.readvertise) { [self] in
      await collectLatest(connection) { [self] isAuthenticated in
        guard isAuthenticated else { return }
        // Only a cancellation comes out: collectLatest's, or the job's.
        try? await readvertise()
      }
    }
  }

  /// One connection's passes (see `observeConnectionForReadvertise()`).
  private func readvertise() async throws {
    // Cancelled by collectLatest if the connection changes again first.
    try await clock.sleep(for: Self.readvertiseDelay)
    do {
      // Runs for as long as this connection holds; collectLatest cancels it
      try await readvertiseReceiveDidsUseCase().readvertiseUntilCancelled()
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The use case already catches per source and per DID; this is the backstop. The type only:
      // an error's message can carry identifiers.
      log.error("Could not re-advertise receive DIDs: \(errorTypeName(error))")
    }
  }

  // MARK: - The push registration

  /// Brings this install's push registration up to date each time the connection becomes usable
  /// (`docs/protocols/push.md`, "Registration"): a connection whose session lists `push/1` gets the
  /// `push-register` or `push-unregister` the intent owes, and any other gets nothing. An
  /// authenticated connection exists only inside a session a PIN opened, so no push service is
  /// contacted for it before a PIN.
  ///
  /// It also brings it up to date once a day for as long as the connection stays up
  /// (`AppConstants.Mediator.readvertiseInterval`).
  ///
  /// It brings it up to date again each time the user allows notifications while the connection
  /// is usable: `message` is registered only while a message wake can show, and the PIN's
  /// permission dialog is usually still open when the connection's own pass runs. That pass is
  /// not cancelled for it; the registrar sends one push frame at a time, so the second waits for
  /// the first.
  ///
  /// Runs on tasks of their own and never propagates a failure. `collectLatest` cancels a pass
  /// when the connection flaps again; the registrar records a registration as owed before its
  /// frame goes out, so the next connection sends it again.
  private func observeConnectionForPushRegistration() {
    let connection = webSocketRepository.observeIsConnected()
    let grants = notificationPermissionPrompter.grants
    launch(.pushRegistration) { [self] in
      await collectLatest(connection) { [self] isAuthenticated in
        guard isAuthenticated else { return }
        do {
          // Cancelled by collectLatest if the connection changes again first.
          try await clock.sleep(for: Self.pushRegistrationDelay)
          try await syncPushRegistration()
          // A socket that stays up for days sees no new connection, and the mediator keeps a push
          // row for 30 days after its last registration: the registrar renews one that is 7 days
          // old, so a pass a day keeps it inside that. All chats over Tor keep one socket for
          // weeks. It ends with the connection (collectLatest).
          while true {
            try await clock.sleep(
              for: AppConstants.Mediator.readvertiseInterval
                + ReadvertiseReceiveDidsUseCase.randomJitter())
            try await syncPushRegistration()
          }
        } catch {
          // Only a cancellation comes out: collectLatest's, or the job's.
        }
      }
    }
    launch(.notificationGrant) { [self] in
      for await _ in grants {
        defer { state.withLock { $0.grantsHandled += 1 } }
        guard webSocketRepository.isConnected else { continue }
        do {
          try await syncPushRegistration()
        } catch {
          // A cancellation ends the collector, as it ends Android's.
          return
        }
      }
    }
  }

  private func syncPushRegistration() async throws {
    do {
      try await syncPushRegistrationUseCase()()
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The registrar already catches its own failures; this is the backstop. The type only: an
      // error's message can carry identifiers.
      log.error("Could not bring the push registration up to date: \(errorTypeName(error))")
    }
  }

  // MARK: - The session

  /// What the authentication observer reads: a new value of one of the two states.
  private enum AuthStateChange: Sendable {
    case setupCompleted(Bool)
    case authenticated(Bool)
  }

  /// Observes the authentication state and connects or disconnects the WebSocket accordingly.
  ///
  /// The two states are combined as Kotlin's `combine` does, from the moment both have a value,
  /// and a decision equal to the last one is dropped, as `distinctUntilChanged()` drops it. A
  /// cancellation out of the connect or the disconnect ends the observer rather than be logged
  /// and swallowed like a failure.
  private func observeAuthenticationState() {
    let setupCompletedStates = authStateManager.observeIsSetupCompleted()
    let authenticatedStates = authStateManager.observeIsAuthenticated()
    launch(.authStateCollection) { [self] in
      let (changes, changed) = AsyncStream.makeStream(of: AuthStateChange.self)
      await withTaskGroup(of: Void.self) { sources in
        sources.addTask {
          for await value in setupCompletedStates { changed.yield(.setupCompleted(value)) }
        }
        sources.addTask {
          for await value in authenticatedStates { changed.yield(.authenticated(value)) }
        }
        var isSetupCompleted: Bool?
        var isAuthenticated: Bool?
        var lastDecision: Bool?
        decisions: for await change in changes {
          switch change {
          case .setupCompleted(let value): isSetupCompleted = value
          case .authenticated(let value): isAuthenticated = value
          }
          guard let isSetupCompleted, let isAuthenticated else { continue }
          log.debug(
            "Auth state check: setupCompleted=\(isSetupCompleted), authenticated=\(isAuthenticated)"
          )
          let shouldConnect = isSetupCompleted && isAuthenticated
          // Only act when the value actually changes
          if shouldConnect == lastDecision { continue }
          lastDecision = shouldConnect
          log.info("WebSocket connection decision: shouldConnect=\(shouldConnect)")
          do {
            if shouldConnect {
              log.info("TRIGGERING WEBSOCKET CONNECTION - User authenticated and setup completed")
              try await connectWebSocket()
            } else {
              log.info("DISCONNECTING WEBSOCKET - User not authenticated")
              try await disconnectWebSocket()
            }
          } catch {
            // Only a cancellation comes out of either.
            break decisions
          }
        }
        sources.cancelAll()
      }
    }
  }

  /// Cancels every observer: Android's `cleanup()`. To be called when the WebSocket lifecycle
  /// ends.
  public func cleanup() {
    log.debug("Cleaning up WebSocketInitializer")
    let jobs = state.withLock { state in
      defer { state.jobs = [:] }
      return Array(state.jobs.values)
    }
    for job in jobs { job.cancel() }
  }

  /// Connects to the WebSocket server.
  ///
  /// - Throws: `CancellationError` only; any other failure is logged by its type.
  private func connectWebSocket() async throws {
    do {
      // No isConnected guard here: isConnected means "authenticated", which is false for the
      // whole window between the socket opening and the mediator ACKing our AUTH. Guarding on it
      // would skip handler registration for a connection that is mid-handshake.
      // WebSocketManager.connect() is itself a no-op when a socket already exists, and handlers
      // are keyed by id so re-registering is idempotent.

      // Handlers are registered before connecting. WebSocketManager leaves a message that finds
      // no handler unjournaled and unACKed, so every frame of the new socket must find the full
      // set. Registration is keyed and idempotent.
      for handler in messageHandlers {
        log.debug("Registering incoming \(handler.name) handler")
        webSocketRepository.addMessageHandler(id: handler.id, handler: handler.handle)
      }

      // Subscribed before any frame can make one: a mailbox's sessions are served with no
      // connection of the main socket
      readMailboxSessions()

      // Frames a previous session took in and did not finish run before the first frame of this
      // connection. A failure leaves the rows PENDING for the next session.
      log.debug("Replaying pending inbound messages")
      await webSocketRepository.replayInbox()

      // The whistle links follow the session: they take frames into the same pipeline, so they
      // start after the handlers are in place
      whistleSession.onSessionOpen()
      state.withLock { $0.linksOpened = true }

      if await mainSocketWanted() {
        log.debug("Attempting WebSocket connection...")
        _ = try await connectWebSocketUseCase()
      } else {
        log.debug("The main socket is not wanted: every receive DID is a mailbox")
      }
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The type only: an error's message can carry an address.
      log.error("Failed to connect WebSocket: \(errorTypeName(error))")
    }
  }

  /// The set of main-bound receive DIDs may have changed: dials the main socket when it is wanted
  /// now and drops it when it is not, leaving the session's links and handlers as they are. Does
  /// nothing outside a session.
  ///
  /// - Throws: `CancellationError` only; any other failure is logged by its type.
  public func mainSocketDemandChanged() async throws {
    guard state.withLock({ $0.linksOpened }) else { return }
    do {
      if await mainSocketWanted() {
        _ = try await connectWebSocketUseCase()
      } else {
        _ = try await disconnectWebSocketUseCase()
      }
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.error("Failed to follow the main socket's demand: \(errorTypeName(error))")
    }
  }

  /// Disconnects from the WebSocket server.
  ///
  /// - Throws: `CancellationError` only; any other failure is logged by its type.
  private func disconnectWebSocket() async throws {
    do {
      // No isConnected guard here either: a socket that is open but not yet authenticated reports
      // isConnected == false, and skipping the disconnect would leave it dangling (still
      // reconnecting in the background) after the user logs out. WebSocketManager.disconnect() is
      // safe to call when there is nothing to close.
      //
      // The whistle links end first: their origins are retired before the handlers go, so a frame
      // still in the pipeline is neither handled nor ACKed, and Tor stops with them. A process
      // that never opened a session (the login screen) has no link to end.
      let opened = state.withLock { state in
        defer { state.linksOpened = false }
        return state.linksOpened
      }
      state.withLock { $0.jobs.removeValue(forKey: .mailboxSessions) }?.cancel()
      if opened { await whistleSession.onSessionClosed() }

      log.debug("Attempting WebSocket disconnection...")
      _ = try await disconnectWebSocketUseCase()

      // WebSocketManager's dispatch snapshots the handlers and then checks that disconnect() has
      // not retired the message's connection, so handlers may only be removed after
      // disconnect(). A snapshot that passes that check is then complete.
      for handler in messageHandlers {
        log.debug("Removing incoming \(handler.name) handler")
        webSocketRepository.removeMessageHandler(id: handler.id)
      }
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The type only: an error's message can carry an address.
      log.error("Failed to disconnect WebSocket: \(errorTypeName(error))")
    }
  }

  // MARK: - Jobs

  /// Starts `body` as `job` once the one it replaces is cancelled: Android's `job?.cancel()`
  /// followed by `job = coroutineScope.launch { ... }`.
  private func launch(_ job: Job, _ body: @escaping @Sendable () async -> Void) {
    let state = state
    state.withLock { current in
      current.jobs[job]?.cancel()
      current.running += 1
      current.jobs[job] = Task {
        defer { state.withLock { $0.running -= 1 } }
        // A task cancelled before it starts still runs, unlike a Kotlin coroutine.
        if Task.isCancelled { return }
        await body()
      }
    }
  }
}
