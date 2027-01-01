import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import Observation
import os

/// The session flags the modal host follows: the parts of `AuthenticationStateManager` it reads.
protocol SessionStateSource: Sendable {
  func observeIsAuthenticated() -> AsyncStream<Bool>
  func observeIsSetupCompleted() -> AsyncStream<Bool>
}

extension AuthenticationStateManager: SessionStateSource {}

/// The use cases of the modal host, each built when it is first asked for: nyx-android's
/// `dagger.Lazy` use cases of `GlobalModalManager`. Each reaches the database, which opens after
/// the PIN, so none is built before a modal needs it. A build that fails, as one before the PIN
/// does, throws. A build is awaited, so the database it may open opens away from the main actor.
public struct GlobalModalUseCases: Sendable {
  public var acceptInvitation: @Sendable () async throws -> AcceptInvitationUseCase
  public var generateInviteQrCode: @Sendable () async throws -> GenerateInviteQrCodeWithRetryUseCase
  public var createGroup: @Sendable () async throws -> CreateGroupUseCase
  public var acceptGroupInvite: @Sendable () async throws -> AcceptGroupInviteUseCase
  public var rejectGroupInvite: @Sendable () async throws -> RejectGroupInviteUseCase
  public var getPendingGroupInvites: @Sendable () async throws -> GetPendingGroupInvitesUseCase
  public var observePendingInvitations:
    @Sendable () async throws -> ObservePendingInvitationsUseCase
  public var dismissPendingInvitation: @Sendable () async throws -> DismissPendingInvitationUseCase
  /// How a linked device, which makes no root of its own, asks the main device for a group.
  public var relay: @Sendable () async -> (any CodeRelay)?

  public init(
    acceptInvitation: @escaping @Sendable () async throws -> AcceptInvitationUseCase,
    generateInviteQrCode:
      @escaping @Sendable () async throws -> GenerateInviteQrCodeWithRetryUseCase,
    createGroup: @escaping @Sendable () async throws -> CreateGroupUseCase,
    acceptGroupInvite: @escaping @Sendable () async throws -> AcceptGroupInviteUseCase,
    rejectGroupInvite: @escaping @Sendable () async throws -> RejectGroupInviteUseCase,
    getPendingGroupInvites: @escaping @Sendable () async throws -> GetPendingGroupInvitesUseCase,
    observePendingInvitations:
      @escaping @Sendable () async throws -> ObservePendingInvitationsUseCase,
    dismissPendingInvitation:
      @escaping @Sendable () async throws -> DismissPendingInvitationUseCase,
    relay: @escaping @Sendable () async -> (any CodeRelay)? = { nil }
  ) {
    self.relay = relay
    self.acceptInvitation = acceptInvitation
    self.generateInviteQrCode = generateInviteQrCode
    self.createGroup = createGroup
    self.acceptGroupInvite = acceptGroupInvite
    self.rejectGroupInvite = rejectGroupInvite
    self.getPendingGroupInvites = getPendingGroupInvites
    self.observePendingInvitations = observePendingInvitations
    self.dismissPendingInvitation = dismissPendingInvitation
  }
}

/// The app-wide modals: the invite sheet, the sheet that accepts a connection invitation, the
/// create-group sheet and the sheet that joins a group. The port of nyx-android's
/// `GlobalModalManager`, an app-scoped object the root view hosts above every screen.
///
/// It runs on the main actor. Android guards the accept modal and its queue with a lock; here the
/// stored invitations reach the manager on the main actor, which serialises them with the user's
/// answers. The accept sheet is driven by the stored invitations (`observePendingConnectionInvites()`),
/// not by the handler: the handler writes the row and the sheet reads it, so an invitation survives
/// the process dying or the app being locked while it waits.
///
/// It starts following the pending group invites and the stored connection invitations when
/// `start()` is called, once, by the app container, where Android's constructor starts the
/// collectors.
@MainActor
@Observable
public final class GlobalModalManager: BaseViewModel {
  public private(set) var inviteModalState = InviteModalState()
  public private(set) var acceptInvitationModalState = AcceptInvitationModalState()
  public private(set) var contactExistsModalState = ContactExistsModalState()
  public private(set) var createGroupModalState = CreateGroupModalState()
  public private(set) var groupInviteModalState = GroupInviteModalState()
  /// Whether the notice that a page of the chats could not be read is up.
  public private(set) var chatsDamagedVisible = false

  /// Whether any of them is open, for the blur behind it.
  var isAnyModalVisible: Bool {
    chatsDamagedVisible || inviteModalState.isVisible || acceptInvitationModalState.isVisible
      || contactExistsModalState.isVisible || createGroupModalState.isVisible
      || groupInviteModalState.isVisible
  }

  @ObservationIgnored private let useCases: GlobalModalUseCases
  @ObservationIgnored private let session: any SessionStateSource
  @ObservationIgnored private let navigationHandler: any NavigationHandler
  @ObservationIgnored private let messages = EventFeed<L10nKey>()
  @ObservationIgnored private let deletesAsked = EventFeed<String>()

  /// Connection invitations the user has accepted or ignored in this process, by nonce and sender:
  /// the stored row is removed on an answer, but the stream that reported it may still list it, and
  /// an invitation the user dismissed must not come back with it. Two scans of one QR code share
  /// the nonce and come from two DIDs, so ignoring one does not hide the other. The
  /// pending-connection record is left to expire on its own, so the same code can be scanned
  /// again on purpose.
  @ObservationIgnored private var handledConnectionInvites: Set<InvitationKey> = []
  /// The nonces of the QR codes an accept went through for: once one scan is accepted, the other
  /// scans of that code are refused, so none is offered.
  @ObservationIgnored private var acceptedConnectionNonces: Set<String> = []
  /// Invitations that arrived while the accept modal showed another one, in arrival order. Each is
  /// also a stored row until the user answers it, so this queue is only the order of the prompts:
  /// one lost with the process comes back from the store at the next PIN.
  @ObservationIgnored private var queuedConnectionInvites: [ConnectionInvitation] = []
  /// What the scanner's "verified in person" runs, while the contact-exists modal offers it.
  @ObservationIgnored private var verifyInPerson: (@MainActor () async -> Void)?
  /// What the QR scanner's invite sheet hands the name to: it returns once the invite was sent or
  /// failed.
  @ObservationIgnored private var qrScanInviteCallback: (@MainActor (String) async -> Void)?
  /// Which showing of the invite sheet this is: a send that outlives its sheet, closed meanwhile,
  /// must not close the next one.
  @ObservationIgnored private var inviteSheetNumber = 0
  /// Group invites the user accepted or ignored, which the pending-invite stream may still list:
  /// the row's id with the time its invite arrived, so an ignored invite its inviter sends again,
  /// which keeps its id but arrives anew, shows again.
  @ObservationIgnored private var handledInvites: Set<HandledInvite> = []

  private struct HandledInvite: Hashable {
    let id: String
    let receivedAt: Int64

    init(_ invite: IncomingGroupInvite) {
      id = invite.id
      receivedAt = invite.receivedAt
    }
  }

  private func markHandled(_ invite: IncomingGroupInvite?) {
    if let invite, !KotlinText.isBlank(invite.id) { handledInvites.insert(HandledInvite(invite)) }
  }
  /// The session flags as last read, nil until each has a value, and whether they made an open
  /// session, nil until both had one (Kotlin's `combine`).
  @ObservationIgnored private var isAuthenticated: Bool?
  @ObservationIgnored private var isSetupCompleted: Bool?
  @ObservationIgnored private(set) var isSessionOpen: Bool?
  /// The followers of the two flags, and the query of the open session, cancelled when the manager
  /// goes.
  @ObservationIgnored private let observers = TaskBag()
  @ObservationIgnored private let pendingInvitesQuery = TaskBag()
  /// The query of the stored connection invitations of the open session.
  @ObservationIgnored private let connectionInvitesQuery = TaskBag()

  init(
    useCases: GlobalModalUseCases,
    session: any SessionStateSource,
    navigationHandler: any NavigationHandler,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.useCases = useCases
    self.session = session
    self.navigationHandler = navigationHandler
    super.init(logCategory: .app, globalErrorHandler: globalErrorHandler)
  }

  public convenience init(
    useCases: GlobalModalUseCases,
    authenticationStateManager: AuthenticationStateManager,
    navigationHandler: any NavigationHandler
  ) {
    self.init(
      useCases: useCases, session: authenticationStateManager,
      navigationHandler: navigationHandler)
  }

  /// One-shot confirmations, as string keys: Android's `transientMessages`. A new stream per
  /// reader; a message sent while nobody reads is dropped, as a `SharedFlow` without subscribers
  /// drops it, and a reader that falls behind keeps the newest one.
  public func transientMessages() -> AsyncStream<L10nKey> {
    messages.subscribe()
  }

  /// The name of each chat deleted with the box "also delete for them" ticked: the shell says that
  /// the other side was asked to erase its copy.
  public func deleteAsked() -> AsyncStream<String> {
    deletesAsked.subscribe()
  }

  /// Says that the other side of a chat called `name` was asked to erase its copy.
  public func announceDeleteAsked(name: String) {
    deletesAsked.send(name)
  }

  /// Starts following the pending group invites and the stored connection invitations. Called once;
  /// later calls do nothing.
  public func start() {
    guard observers.isEmpty else { return }
    observePendingGroupInvites()
  }

  // MARK: - Invite

  /// Shows the invite sheet with `contactName` filled in.
  public func showInviteModal(contactName: String = "") {
    inviteSheetNumber += 1
    var state = inviteModalState
    state.isVisible = true
    state.contactName = contactName
    state.profileInitials = generateInitials(contactName)
    state.error = nil
    state.errorAttempts = nil
    state.isQrScanMode = false
    inviteModalState = state
  }

  /// Shows the invite sheet for the contact the QR scanner found; Invite hands the name to
  /// `onInvite` instead of generating a code. The sheet shows its progress until `onInvite`
  /// returns, and the scanner shows the outcome.
  public func showQrScanInviteModal(
    contactName: String = "", onInvite: @escaping @MainActor (String) async -> Void
  ) {
    qrScanInviteCallback = onInvite
    inviteSheetNumber += 1
    var state = inviteModalState
    state.isVisible = true
    state.contactName = contactName
    state.profileInitials = generateInitials(contactName)
    state.error = nil
    state.errorAttempts = nil
    state.isQrScanMode = true
    inviteModalState = state
  }

  /// Opens the chat the "already in your contacts" modal names, and closes the modal.
  public func openExistingChat() {
    let conversationId = contactExistsModalState.conversationId
    hideContactExistsModal()
    guard !KotlinText.isBlank(conversationId) else { return }
    navigationHandler.send(ScreenNavigation.modalOpenedChat(conversationId))
  }

  /// Says that the code just read is the contact `contactName`'s, whose chat `conversationId`
  /// exists. With `verifyInPerson`, which a camera scan gives, the modal also offers the person to
  /// say that they read the code in person; the closure runs only on that tap.
  public func showContactExistsModal(
    conversationId: String, contactName: String,
    verifyInPerson: (@MainActor () async -> Void)? = nil
  ) {
    self.verifyInPerson = verifyInPerson
    contactExistsModalState = ContactExistsModalState(
      isVisible: true, conversationId: conversationId, contactName: contactName,
      canVerify: verifyInPerson != nil)
  }

  /// The person said they read the contact's code in person: the modal closes and the scanner's
  /// closure runs.
  public func confirmVerifiedInPerson() {
    let verify = verifyInPerson
    hideContactExistsModal()
    guard let verify else { return }
    launchWithErrorHandling { await verify() }
  }

  public func showChatsDamagedModal() {
    chatsDamagedVisible = true
  }

  public func hideChatsDamagedModal() {
    chatsDamagedVisible = false
  }

  public func hideContactExistsModal() {
    verifyInPerson = nil
    contactExistsModalState = ContactExistsModalState()
  }

  /// Announces `key` once, as the confirmations of the modals are: the QR scanner's "Invite sent"
  /// uses it.
  public func showTransientMessage(_ key: L10nKey) {
    messages.send(key)
  }

  public func hideInviteModal() {
    inviteModalState = InviteModalState()
  }

  public func updateContactName(_ name: String) {
    inviteModalState.contactName = name
    inviteModalState.profileInitials = generateInitials(name)
    inviteModalState.error = nil
    inviteModalState.errorAttempts = nil
  }

  /// Generates the invite code for the name in the sheet, or hands the name to the QR scanner
  /// that opened the sheet.
  public func generateInviteQrCode() {
    let current = inviteModalState
    if KotlinText.isBlank(current.contactName) {
      inviteModalState.error = .inviteErrorContactNameRequired
      return
    }
    // A second tap while the first runs would make a second code and orphan its pairwise DID
    if current.isLoading { return }
    if current.isQrScanMode {
      // The sheet stays up, loading, until the invite has been sent or has failed: closing it at
      // the tap would show the camera again while the send still runs, with nobody to tell how
      // it ended.
      let callback = qrScanInviteCallback
      let sheetNumber = inviteSheetNumber
      inviteModalState.isLoading = true
      inviteModalState.error = nil
      inviteModalState.errorAttempts = nil
      launchWithErrorHandling { [weak self] in
        // Whatever the send came to, even a throw or a cancellation: never a sheet stuck loading.
        // A sheet closed meanwhile, and another one shown, is not this send's to close.
        defer {
          if let self, inviteSheetNumber == sheetNumber {
            hideInviteModal()
            qrScanInviteCallback = nil
          }
        }
        await callback?(current.contactName)
      }
      return
    }
    inviteModalState.isLoading = true
    inviteModalState.error = nil
    inviteModalState.errorAttempts = nil
    launchWithErrorHandling { [weak self] in
      guard let self else { return }
      let result: GenerateInviteQrCodeWithRetryUseCase.Result
      do {
        result = try await useCases.generateInviteQrCode()(current.contactName)
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        log.warning("QR invite generation threw: \(errorTypeName(error))")
        inviteModalState.isLoading = false
        inviteModalState.error = .inviteErrorQrGenerationFailed
        return
      }
      switch result {
      case .success(let qrCode, let qrData):
        inviteModalState.isLoading = false
        inviteModalState.qrCode = qrCode
        inviteModalState.qrData = qrData
        inviteModalState.error = nil
      case .error(_, let attemptsUsed):
        // The message is the data layer's diagnostic text; it is never shown.
        log.warning("QR invite generation failed after \(attemptsUsed) attempts")
        inviteModalState.isLoading = false
        inviteModalState.error = .inviteErrorQrGenerationFailed
        inviteModalState.errorAttempts = attemptsUsed
      case .needsConnection:
        inviteModalState.isLoading = false
        inviteModalState.error = .errorNeedsConnection
        inviteModalState.errorAttempts = nil
      case .mainOnly:
        inviteModalState.isLoading = false
        inviteModalState.error = .maximumFromMainDevice
        inviteModalState.errorAttempts = nil
      }
    }
  }

  // MARK: - Accept invitation

  /// Shows the accept sheet for `invitation`, unless the user already answered it in this process.
  /// While the sheet shows another invitation, this one waits its turn; one already on screen or
  /// waiting is dropped. The one on screen is never swapped out, so an accept's result lands on
  /// the invitation it was for. Names and ids are not logged.
  public func showAcceptInvitationModal(_ invitation: ConnectionInvitation) {
    if isAnswered(invitation) {
      log.debug("Invitation already handled in this session - not prompting again")
      return
    }
    if let shown = acceptInvitationModalState.invitation {
      if shown.isSameInvitation(invitation)
        || queuedConnectionInvites.contains(where: { $0.isSameInvitation(invitation) })
      {
        log.debug("Invitation already on screen or waiting - not prompting twice")
      } else {
        queuedConnectionInvites.append(invitation)
        log.debug("Another invitation is on screen - this one waits its turn")
      }
      return
    }
    acceptInvitationModalState = acceptModalState(for: invitation)
  }

  /// Hides the accept sheet, then shows the next waiting invitation the user has not answered.
  public func hideAcceptInvitationModal() {
    var next: ConnectionInvitation?
    while !queuedConnectionInvites.isEmpty {
      let candidate = queuedConnectionInvites.removeFirst()
      // A waiting one can be answered already: another scan of the same code, accepted.
      if !isAnswered(candidate) {
        next = candidate
        break
      }
    }
    acceptInvitationModalState = next.map(acceptModalState(for:)) ?? AcceptInvitationModalState()
  }

  /// Accepts the invitation on screen. One accept at a time: a tap while one is in flight is
  /// ignored, so one invitation cannot send two accepts. The sheet cannot be dismissed meanwhile
  /// (`ignoreInvitation`) and keeps its invitation, and whatever ends the accept lets it go
  /// (`releaseUnsettledAccept`).
  public func acceptInvitation() {
    let current = acceptInvitationModalState
    guard let invitation = current.invitation, !current.isLoading else { return }
    acceptInvitationModalState.isLoading = true
    acceptInvitationModalState.error = nil
    launchWithErrorHandling { [weak self] in
      guard let self else { return }
      // A no-op once a result settled the sheet. Otherwise the accept ended without one: its
      // use case could not be built, or it was cancelled.
      defer { releaseUnsettledAccept(invitation) }
      let result = try await useCases.acceptInvitation()(
        AcceptInvitationRequest(
          inviteId: invitation.inviteId,
          senderDid: invitation.senderDid,
          senderName: invitation.senderName,
          receiverDid: invitation.receiverDid))
      if case .success = result {
        // Remembered before the sheet closes: the stored invitations may still list it, and the
        // other scans of its code are refused now.
        handledConnectionInvites.insert(InvitationKey(invitation))
        acceptedConnectionNonces.insert(invitation.inviteId)
      }
      guard isShowing(invitation) else {
        log.warning("Accept finished after its invitation left the modal - result not shown")
        return
      }
      switch result {
      case .success(let conversationId):
        hideAcceptInvitationModal()
        messages.send(.inviteAcceptedConfirmation)
        // Straight into the conversation that now exists.
        navigationHandler.send(ScreenNavigation.modalOpenedChat(conversationId))
      case .rejected(let reason):
        acceptInvitationModalState.isLoading = false
        acceptInvitationModalState.error = reason.messageKey
      case .needsConnection:
        acceptInvitationModalState.isLoading = false
        acceptInvitationModalState.error = .errorNeedsConnection
      case .error:
        // The message is the data layer's diagnostic text; it is never shown.
        acceptInvitationModalState.isLoading = false
        acceptInvitationModalState.error = .inviteErrorAcceptFailed
      }
    }
  }

  /// Lets go of a sheet whose accept of `invitation` ended without a result: it stops loading and
  /// shows the generic error, so the user can retry or dismiss. Leaves alone a sheet a result
  /// settled or one that moved on to another invitation.
  private func releaseUnsettledAccept(_ invitation: ConnectionInvitation) {
    let state = acceptInvitationModalState
    guard state.isLoading, state.invitation?.isSameInvitation(invitation) == true else { return }
    log.warning("Accept ended without a result - modal released")
    acceptInvitationModalState.isLoading = false
    acceptInvitationModalState.error = .inviteErrorAcceptFailed
  }

  /// Ignores the invitation on screen. Nothing goes back on the wire, which would tell the sender
  /// this pairwise DID is live. The stored invitation is removed, so it is not offered again after
  /// a restart, and remembered in this process, so the stream that still lists it does not bring
  /// it back; the pending connection stays, so the QR code can still be scanned.
  /// Does nothing while an accept is in flight, whose result belongs on this sheet.
  public func ignoreInvitation() {
    let state = acceptInvitationModalState
    if state.isLoading {
      log.debug("Ignore while the accept is in flight - modal kept open")
      return
    }
    if let ignored = state.invitation, !KotlinText.isBlank(ignored.inviteId) {
      handledConnectionInvites.insert(InvitationKey(ignored))
      launchWithErrorHandling { [weak self] in
        guard let self else { return }
        try await useCases.dismissPendingInvitation()(ignored)
      }
    }
    hideAcceptInvitationModal()
  }

  /// Whether the user answered `invitation` in this process: by accepting or ignoring it, or by
  /// accepting another scan of its code.
  private func isAnswered(_ invitation: ConnectionInvitation) -> Bool {
    handledConnectionInvites.contains(InvitationKey(invitation))
      || acceptedConnectionNonces.contains(invitation.inviteId)
  }

  /// Announces a connection the other side just activated: the scanning side sees no sheet.
  public func notifyConnectionActivated() {
    messages.send(.inviteConnectionActive)
  }

  private func isShowing(_ invitation: ConnectionInvitation) -> Bool {
    acceptInvitationModalState.invitation?.isSameInvitation(invitation) == true
  }

  private func acceptModalState(for invitation: ConnectionInvitation)
    -> AcceptInvitationModalState
  {
    AcceptInvitationModalState(
      isVisible: true, invitation: invitation,
      profileInitials: generateInitials(invitation.senderName))
  }

  // MARK: - Create group

  /// Counts the times the sheet was closed: a create that outlives its sheet must not touch the
  /// next one.
  @ObservationIgnored private var createGroupModalsClosed = 0

  /// Shows the dialog that names a new group, named `name` to start with. With `sameMembersAs` the
  /// new group starts with our contacts among that group's members.
  public func showCreateGroupModal(name: String = "", sameMembersAs: String? = nil) {
    createGroupModalState.isVisible = true
    createGroupModalState.groupName = name
    createGroupModalState.profileInitials = KotlinText.isBlank(name) ? "" : generateInitials(name)
    createGroupModalState.error = nil
    createGroupModalState.sameMembersAs = sameMembersAs
  }

  public func hideCreateGroupModal() {
    createGroupModalsClosed += 1
    createGroupModalState = CreateGroupModalState()
  }

  public func updateGroupName(_ name: String) {
    createGroupModalState.groupName = name
    createGroupModalState.profileInitials = generateInitials(name)
    createGroupModalState.error = nil
  }

  public func updateGroupPicture(_ jpeg: Data) {
    createGroupModalState.pictureJpeg = jpeg
  }

  /// Creates the group the sheet names and opens its member picker: a new group has one member.
  /// A tap while a create is running does nothing, so one sheet cannot create two groups.
  public func createGroup() {
    let current = createGroupModalState
    if current.isLoading { return }
    if KotlinText.isBlank(current.groupName) {
      createGroupModalState.error = .createGroupErrorNameRequired
      return
    }
    createGroupModalState.isLoading = true
    createGroupModalState.error = nil
    let closedBefore = createGroupModalsClosed
    launchWithErrorHandling { [weak self] in
      guard let self else { return }
      if let relay = await useCases.relay(), await relay.isLinked() {
        // The main device makes the group; this one has none of it until the main device sends it
        let answer = await relay.createGroup(name: KotlinText.trim(current.groupName))
        guard createGroupModalsClosed == closedBefore else { return }
        if answer == .taken { return hideCreateGroupModal() }
        createGroupModalState.isLoading = false
        createGroupModalState.error =
          switch answer {
          case .mainAway: .wordCodeErrorMainDevice
          case .mainOnly: .maximumFromMainDevice
          case .clocksDiffer: .deviceClocksDiffer
          default: .createGroupErrorFailed
          }
        return
      }
      let result: AppResult<Conversation>
      do {
        result = try await useCases.createGroup()(
          groupName: current.groupName, picture: current.pictureJpeg)
      } catch {
        result = .error(error.toAppError())
      }
      guard createGroupModalsClosed == closedBefore else { return }
      if case .success(let conversation) = result {
        hideCreateGroupModal()
        // The conversation id and the protocol group id are the same value.
        navigationHandler.send(
          ScreenNavigation.modalCreatedGroup(
            conversation.id, sameMembersAs: current.sameMembersAs))
      } else {
        // The error's message is the data layer's diagnostic text; it is never shown.
        log.warning("Group creation failed")
        createGroupModalState.isLoading = false
        createGroupModalState.error =
          result.isSocketNotConnected ? .errorNeedsConnection : .createGroupErrorFailed
      }
    }
  }

  // MARK: - Group invite

  /// Follows the pending group invites while the session is open (authenticated and set up), and
  /// shows the first one the user has not answered. A stream that fails ends that session's query
  /// only; the next session queries again.
  private func observePendingGroupInvites() {
    let authenticated = session.observeIsAuthenticated()
    let setupCompleted = session.observeIsSetupCompleted()
    observers.add(
      Task { @MainActor [weak self] in
        for await value in authenticated { self?.sessionFlagsChanged(authenticated: value) }
      })
    observers.add(
      Task { @MainActor [weak self] in
        for await value in setupCompleted { self?.sessionFlagsChanged(setupCompleted: value) }
      })
  }

  /// `isAuthenticated && isSetupCompleted`, distinct until changed.
  private func sessionFlagsChanged(authenticated: Bool? = nil, setupCompleted: Bool? = nil) {
    if let authenticated { isAuthenticated = authenticated }
    if let setupCompleted { isSetupCompleted = setupCompleted }
    guard let isAuthenticated, let isSetupCompleted else { return }
    let open = isAuthenticated && isSetupCompleted
    guard open != isSessionOpen else { return }
    isSessionOpen = open
    sessionChanged(isOpen: open)
  }

  /// Ends the query of the session that closed, and starts one for a session that opened.
  private func sessionChanged(isOpen: Bool) {
    pendingInvitesQuery.cancelAll()
    connectionInvitesQuery.cancelAll()
    guard isOpen else {
      receivePendingInvites([])
      return
    }
    let useCases = useCases
    connectionInvitesQuery.add(
      Task { @MainActor [weak self] in
        do {
          let invitations = try await useCases.observePendingInvitations()()
          for try await list in invitations {
            for invitation in list { self?.showAcceptInvitationModal(invitation) }
          }
        } catch is CancellationError {
          // The session closed.
        } catch {
          if Task.isCancelled { return }
          self?.log.warning("Pending invitation stream failed: \(errorTypeName(error))")
        }
      })
    pendingInvitesQuery.add(
      Task { @MainActor [weak self] in
        do {
          let invites = try await useCases.getPendingGroupInvites()()
          for try await list in invites {
            self?.receivePendingInvites(list)
          }
        } catch is CancellationError {
          // The session closed.
        } catch {
          if Task.isCancelled { return }
          self?.log.warning("Pending group invite stream failed: \(errorTypeName(error))")
          self?.receivePendingInvites([])
        }
      })
  }

  private func receivePendingInvites(_ invites: [IncomingGroupInvite]) {
    let next = invites.first {
      !KotlinText.isBlank($0.id) && !handledInvites.contains(HandledInvite($0))
    }
    // The sheet's invite was answered elsewhere, or is gone: it closes, and the next one shows. A
    // join of its own that runs ends it by itself, unless there is nothing left to show.
    if groupInviteModalState.isVisible, next == nil || !groupInviteModalState.isLoading,
      !invites.contains(where: { $0.id == groupInviteModalState.inviteId })
    {
      hideGroupInviteModal()
    }
    if let next, !groupInviteModalState.isVisible {
      showGroupInviteModal(next)
    }
  }

  /// Shows the join sheet for `invite`. Names and ids are not logged.
  public func showGroupInviteModal(_ invite: IncomingGroupInvite) {
    groupInviteModalState.isVisible = true
    groupInviteModalState.invite = invite
    groupInviteModalState.inviteId = invite.id
    groupInviteModalState.profileInitials = generateInitials(invite.groupName)
    groupInviteModalState.error = nil
  }

  public func hideGroupInviteModal() {
    groupInviteModalState = GroupInviteModalState()
  }

  /// Joins the group of the sheet's invite and opens its chat.
  public func acceptGroupInvite() {
    let inviteId = groupInviteModalState.inviteId
    let invite = groupInviteModalState.invite
    if KotlinText.isBlank(inviteId) {
      groupInviteModalState.error = .groupInviteErrorInvalid
      return
    }
    groupInviteModalState.isLoading = true
    groupInviteModalState.error = nil
    launchWithErrorHandling { [weak self] in
      guard let self else { return }
      if let relay = await useCases.relay(), await relay.isLinked() {
        let answer: CodeRelayAnswer =
          if let invite { await relay.acceptGroup(invite) } else { .refused }
        if answer == .taken {
          markHandled(invite)
          hideGroupInviteModal()
        } else {
          groupInviteModalState.isLoading = false
          groupInviteModalState.error =
            answer == .mainOnly ? .maximumFromMainDevice : .groupInviteErrorAcceptFailed
        }
        return
      }
      let result: AppResult<String>
      do {
        result = try await useCases.acceptGroupInvite()(inviteId: inviteId)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        result = .error(error.toAppError())
      }
      if case .success(let groupConversationId) = result {
        markHandled(invite)
        hideGroupInviteModal()
        navigationHandler.send(ScreenNavigation.modalOpenedChat(groupConversationId))
      } else {
        log.warning("Group invite accept failed")
        groupInviteModalState.isLoading = false
        groupInviteModalState.error =
          result.isSocketNotConnected ? .errorNeedsConnection : .groupInviteErrorAcceptFailed
      }
    }
  }

  /// Closes the sheet for this run without answering it: the invite stays pending and returns at
  /// the next start.
  public func dismissGroupInvite() {
    markHandled(groupInviteModalState.invite)
    hideGroupInviteModal()
  }

  /// Declines the sheet's invite and closes the sheet; the decline goes out on its own.
  public func rejectGroupInvite() {
    let inviteId = groupInviteModalState.inviteId
    if !KotlinText.isBlank(inviteId) {
      markHandled(groupInviteModalState.invite)
      launchWithErrorHandling { [weak self] in
        guard let self else { return }
        _ = try await useCases.rejectGroupInvite()(inviteId: inviteId)
      }
    }
    hideGroupInviteModal()
  }
}

extension GlobalModalManager: InvitationPrompter {
  public nonisolated func announceConnectionActive() {
    Task { @MainActor [weak self] in self?.notifyConnectionActivated() }
  }

}

extension ConnectionInvitation {
  /// The same INVITE: one invite id from one sender. Two scans of one code share the id and
  /// differ in the sender's DID.
  fileprivate func isSameInvitation(_ other: ConnectionInvitation) -> Bool {
    inviteId == other.inviteId && senderDid == other.senderDid
  }
}

/// What names one invitation: the nonce of its QR code and the sender's DID. It prints nothing.
private struct InvitationKey: Hashable, CustomStringConvertible, CustomDebugStringConvertible {
  let inviteId: String
  let senderDid: String

  init(_ invitation: ConnectionInvitation) {
    inviteId = invitation.inviteId
    senderDid = invitation.senderDid
  }

  var description: String { "InvitationKey(redacted)" }
  var debugDescription: String { description }
}

/// Tasks cancelled together, by `cancelAll()` or when the bag goes.
final class TaskBag: Sendable {
  private let tasks = OSAllocatedUnfairLock<[Task<Void, Never>]>(initialState: [])

  var isEmpty: Bool { tasks.withLock { $0.isEmpty } }

  var count: Int { tasks.withLock { $0.count } }

  func add(_ task: Task<Void, Never>) {
    tasks.withLock { $0.append(task) }
  }

  func cancelAll() {
    tasks.withLock { tasks in
      for task in tasks { task.cancel() }
      tasks.removeAll()
    }
  }

  deinit {
    cancelAll()
  }
}

/// The one-shot events of the modal host: a `MutableSharedFlow` with no replay and a buffer of one
/// that drops the oldest. Each reader has its own stream; an event reaches the readers there are
/// when it is sent.
@MainActor
final class EventFeed<Event: Sendable> {
  private var readers: [Int: AsyncStream<Event>.Continuation] = [:]
  private var nextReader = 0

  func subscribe() -> AsyncStream<Event> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Event.self, bufferingPolicy: .bufferingNewest(1))
    let id = nextReader
    nextReader += 1
    readers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor in self?.readers.removeValue(forKey: id) }
    }
    return stream
  }

  func send(_ event: Event) {
    for reader in readers.values { reader.yield(event) }
  }
}
