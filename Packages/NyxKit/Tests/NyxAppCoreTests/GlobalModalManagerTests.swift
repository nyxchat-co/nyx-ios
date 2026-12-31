import CoreGraphics
import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxTestSupport
import Testing

@testable import NyxAppCore

/// nyx-android's `GlobalModalManagerTest`. The use cases run over the shared fakes of their
/// repositories, each handed out by a closure that stands for Android's `dagger.Lazy`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct GlobalModalManagerTests {
  nonisolated static let groupId = "group-1"
  nonisolated static let inviteId = "invite-1"
  nonisolated static let conversationId = "conversation-1"

  let invites = FakeInviteRepository()
  let groups = FakeGroupRepository()
  let users = FakeUserRepository()
  /// The mediator socket every use case that needs the connection asks; up unless a test takes it
  /// down.
  let socket = FakeWebSocketRepository(connected: true)
  let navigation = RecordingNavigationHandler()
  /// The pending-invite query of the managers the tests before the PIN build, and of one that
  /// reads a stream the test holds. Not `groups`: the manager `init` builds is authenticated, and
  /// its follower queries `groups` too.
  let pendingQueries = FakeGroupRepository()
  /// The use cases a recording manager built.
  let resolved = NameLog()
  let manager: GlobalModalManager

  init() async {
    let invites = invites
    let groups = groups
    let users = users
    let socket = socket
    let navigation = navigation
    let resolved = resolved
    manager = Self.managerOver(
      FakeSessionState(authenticated: true), invites: invites, groups: groups, users: users,
      socket: socket, navigation: navigation, resolved: resolved, recording: false)
    manager.start()
  }

  // MARK: - Invite

  @Test("showInviteModal updates state correctly")
  func showInviteModal() {
    manager.showInviteModal(contactName: "John Doe")

    let state = manager.inviteModalState
    #expect(state.isVisible)
    #expect(state.contactName == "John Doe")
    #expect(state.profileInitials == "JD")
    #expect(state.error == nil)
  }

  @Test("showInviteModal with empty name shows modal")
  func showInviteModalEmptyName() {
    manager.showInviteModal(contactName: "")

    let state = manager.inviteModalState
    #expect(state.isVisible)
    #expect(state.contactName == "")
    #expect(state.profileInitials == "")
  }

  @Test("hideInviteModal resets state")
  func hideInviteModal() {
    manager.showInviteModal(contactName: "John Doe")

    manager.hideInviteModal()

    let state = manager.inviteModalState
    #expect(!state.isVisible)
    #expect(state.contactName == "")
    #expect(state.profileInitials == "")
    #expect(!state.isLoading)
    #expect(state.error == nil)
  }

  @Test("updateContactName updates name and initials")
  func updateContactName() {
    manager.showInviteModal(contactName: "Initial Name")

    manager.updateContactName("Jane Smith")

    let state = manager.inviteModalState
    #expect(state.contactName == "Jane Smith")
    #expect(state.profileInitials == "JS")
    #expect(state.error == nil)
  }

  @Test("generateInitials works correctly for various inputs")
  func generateInitialsForInvite() {
    let cases = [
      ("John Doe", "JD"), ("Jane", "JA"), ("A", "A"), ("John Middle Doe", "JM"),
      ("john doe", "JD"), ("  Spaced  Name  ", "SN"), ("", ""), ("   ", ""),
    ]
    for (input, expected) in cases {
      manager.updateContactName(input)
      #expect(manager.inviteModalState.profileInitials == expected, "Initials for '\(input)'")
    }
  }

  @Test("should ask for a name before generating an invite code")
  func generateInviteQrCodeNeedsName() {
    manager.showInviteModal(contactName: "  ")

    manager.generateInviteQrCode()

    #expect(manager.inviteModalState.error == .inviteErrorContactNameRequired)
    #expect(!manager.inviteModalState.isLoading)
    #expect(resolved.all.isEmpty)
  }

  @Test(
    "should say a new invite code needs a connection, and spend no retry, when the socket is down")
  func generateInviteNeedsConnection() async {
    socket.connected = false
    manager.showInviteModal(contactName: "Alice")

    manager.generateInviteQrCode()
    await advanceUntilIdle(manager)

    let state = manager.inviteModalState
    #expect(state.error == .errorNeedsConnection)
    #expect(state.errorAttempts == nil)
    #expect(!state.isLoading)
    #expect(!invites.calls.contains { if case .generateInviteLink = $0 { true } else { false } })
  }

  @Test("a linked device at Maximum says on each sheet to do it on the main device")
  func mainOnlySheets() async {
    let manager = Self.managerOver(
      FakeSessionState(authenticated: true), invites: invites, groups: groups, users: users,
      socket: socket, navigation: navigation, resolved: resolved, recording: false,
      relay: MainKeepsEverything())

    manager.showInviteModal(contactName: "Alice")
    manager.generateInviteQrCode()
    await advanceUntilIdle(manager)
    #expect(manager.inviteModalState.error == .maximumFromMainDevice)
    #expect(!manager.inviteModalState.isLoading)

    manager.showCreateGroupModal()
    manager.updateGroupName("Team")
    manager.createGroup()
    await advanceUntilIdle(manager)
    #expect(manager.createGroupModalState.error == .maximumFromMainDevice)
    #expect(!manager.createGroupModalState.isLoading)

    manager.showGroupInviteModal(Self.incomingInvite())
    manager.acceptGroupInvite()
    await advanceUntilIdle(manager)
    #expect(manager.groupInviteModalState.error == .maximumFromMainDevice)
    #expect(!manager.groupInviteModalState.isLoading)
    // Nothing was done on this device in the main device's place
    #expect(!groups.calls.contains(.createGroup(groupName: "Team")))
    #expect(
      !groups.calls.contains {
        if case .acceptIncomingInvite = $0 { true } else { false }
      })
    #expect(!invites.calls.contains(.generateInviteLink(contactName: "Alice")))
  }

  @Test("should make one invite code for two taps in a row")
  func generateInviteIgnoresASecondTap() async {
    manager.showInviteModal(contactName: "Alice")
    let (finish, finishLink) = AsyncStream.makeStream(of: Void.self)
    invites.stub {
      $0.generateInviteLink = { _ in
        for await _ in finish {}
        return .error(AppError.generalError(message: "refused"))
      }
    }
    func links() -> Int {
      invites.calls.filter { if case .generateInviteLink = $0 { true } else { false } }.count
    }

    manager.generateInviteQrCode()
    manager.generateInviteQrCode()
    #expect(await waitUntil { links() == 1 })
    await Task.yield()

    #expect(links() == 1)
    finishLink.finish()
  }

  @Test("should hand the name to the QR scanner, keep loading until it returns, then close")
  func qrScanInviteWaitsForTheSend() async {
    let (finish, finishSend) = AsyncStream.makeStream(of: Void.self)
    var handed: [String] = []
    manager.showQrScanInviteModal(contactName: "Ana") { name in
      handed.append(name)
      for await _ in finish {}
    }

    manager.generateInviteQrCode()
    manager.generateInviteQrCode()

    #expect(await waitUntil { handed == ["Ana"] })
    #expect(manager.inviteModalState.isVisible)
    #expect(manager.inviteModalState.isLoading)

    finishSend.finish()
    #expect(await waitUntil { !manager.inviteModalState.isVisible })
    #expect(handed == ["Ana"])
  }

  @Test("should leave a sheet shown after the send's own was closed to its owner")
  func qrScanInviteDoesNotCloseALaterSheet() async {
    let (finish, finishSend) = AsyncStream.makeStream(of: Void.self)
    var started = false
    var handed: [String] = []
    manager.showQrScanInviteModal(contactName: "Ana") { _ in
      started = true
      for await _ in finish {}
    }
    let idle = manager.runningJobCount
    manager.generateInviteQrCode()
    #expect(await waitUntil { started })
    manager.hideInviteModal()
    manager.showQrScanInviteModal(contactName: "Bo") { handed.append($0) }

    finishSend.finish()
    #expect(await waitUntil { manager.runningJobCount == idle })
    #expect(manager.inviteModalState.isVisible)
    #expect(manager.inviteModalState.contactName == "Bo")

    manager.generateInviteQrCode()
    #expect(await waitUntil { handed == ["Bo"] })
  }

  @Test("should announce a message the scanner asks for, once")
  func transientMessage() async {
    var iterator = manager.transientMessages().makeAsyncIterator()

    manager.showTransientMessage(.qrScanInviteSent)

    #expect(await iterator.next() == .qrScanInviteSent)
  }

  // MARK: - Accept invitation

  @Test("initial accept invitation state is correct")
  func initialAcceptState() {
    let state = manager.acceptInvitationModalState
    #expect(!state.isVisible)
    #expect(state.invitation == nil)
    #expect(state.profileInitials == "")
    #expect(!state.isLoading)
    #expect(state.error == nil)
  }

  @Test("showAcceptInvitationModal updates state correctly")
  func showAcceptInvitationModal() {
    let invitation = Self.connectionInvitation(inviteId: "invite-123")

    manager.showAcceptInvitationModal(invitation)

    let state = manager.acceptInvitationModalState
    #expect(state.isVisible)
    #expect(state.invitation == invitation)
    #expect(state.profileInitials == "JJ")
    #expect(state.error == nil)
  }

  @Test("hideAcceptInvitationModal resets state")
  func hideAcceptInvitationModal() {
    manager.showAcceptInvitationModal(Self.connectionInvitation(inviteId: "invite-123"))

    manager.hideAcceptInvitationModal()

    #expect(manager.acceptInvitationModalState == AcceptInvitationModalState())
  }

  @Test("successful acceptInvitation hides modal")
  func successfulAcceptHides() async {
    manager.showAcceptInvitationModal(Self.connectionInvitation(inviteId: "invite-123"))
    stubAccept(.success(conversationId: "connection-456"))

    manager.acceptInvitation()
    await advanceUntilIdle(manager)

    #expect(!manager.acceptInvitationModalState.isVisible)
    #expect(
      invites.calls.contains {
        if case .acceptInvitation(let request) = $0 {
          request.inviteId == "invite-123" && request.senderDid == "did:example:jacob"
        } else {
          false
        }
      })
  }

  @Test("should open the new conversation when an invitation is accepted")
  func acceptOpensConversation() async {
    manager.showAcceptInvitationModal(Self.connectionInvitation())
    stubAccept(.success(conversationId: Self.conversationId))

    manager.acceptInvitation()
    await advanceUntilIdle(manager)

    #expect(navigation.navigatedRoutes == ["chat/\(Self.conversationId)"])
  }

  @Test("should confirm the connection when an invitation is accepted")
  func acceptConfirms() async {
    let confirmations = manager.transientMessages()
    manager.showAcceptInvitationModal(Self.connectionInvitation())
    stubAccept(.success(conversationId: Self.conversationId))

    manager.acceptInvitation()
    await advanceUntilIdle(manager)

    // A key, so the host resolves it in the user's language.
    var iterator = confirmations.makeAsyncIterator()
    #expect(await iterator.next() == .inviteAcceptedConfirmation)
  }

  @Test("should not prompt again for an invitation the user accepted")
  func noPromptAfterAccept() async {
    let invitation = Self.connectionInvitation()
    manager.showAcceptInvitationModal(invitation)
    stubAccept(.success(conversationId: Self.conversationId))
    manager.acceptInvitation()
    await advanceUntilIdle(manager)

    // The mediator redelivers the same INVITE.
    manager.showAcceptInvitationModal(invitation)

    #expect(!manager.acceptInvitationModalState.isVisible)
  }

  @Test("should not prompt again for an invitation the user ignored")
  func noPromptAfterIgnore() {
    let invitation = Self.connectionInvitation()
    manager.showAcceptInvitationModal(invitation)
    manager.ignoreInvitation()

    manager.showAcceptInvitationModal(invitation)

    #expect(!manager.acceptInvitationModalState.isVisible)
  }

  @Test("should still prompt for a different invitation after one was ignored")
  func promptForAnotherAfterIgnore() {
    manager.showAcceptInvitationModal(Self.connectionInvitation())
    manager.ignoreInvitation()

    manager.showAcceptInvitationModal(Self.connectionInvitation(inviteId: "invite-456"))

    #expect(manager.acceptInvitationModalState.isVisible)
  }

  @Test("should announce a connection the other side just activated")
  func announceActivated() async {
    let confirmations = manager.transientMessages()

    manager.notifyConnectionActivated()

    var iterator = confirmations.makeAsyncIterator()
    #expect(await iterator.next() == .inviteConnectionActive)
  }

  @Test("failed acceptInvitation shows error and keeps modal open")
  func failedAcceptShowsError() async {
    manager.showAcceptInvitationModal(Self.connectionInvitation(inviteId: "invite-123"))
    stubAccept(.failed(message: "Connection failed"))

    manager.acceptInvitation()
    await advanceUntilIdle(manager)

    let state = manager.acceptInvitationModalState
    #expect(state.isVisible)
    // A generic failure shows the generic text, never the diagnostic one.
    #expect(state.error == .inviteErrorAcceptFailed)
    #expect(!state.isLoading)
  }

  @Test("an accept with no connection says it needs one, and can be tried again online")
  func acceptNeedsConnection() async {
    manager.showAcceptInvitationModal(Self.connectionInvitation(inviteId: "invite-123"))
    stubAccept(.needsConnection)

    manager.acceptInvitation()
    await advanceUntilIdle(manager)

    let state = manager.acceptInvitationModalState
    #expect(state.isVisible)
    #expect(state.error == .errorNeedsConnection)
    #expect(!state.isLoading)
  }

  @Test("rejected acceptInvitation shows the localized reason")
  func rejectedAcceptShowsReason() async {
    manager.showAcceptInvitationModal(Self.connectionInvitation(inviteId: "invite-123"))
    stubAccept(.rejected(reason: .expired))

    manager.acceptInvitation()
    await advanceUntilIdle(manager)

    let state = manager.acceptInvitationModalState
    #expect(state.isVisible)
    #expect(state.error == .inviteErrorExpired)
  }

  @Test("unsolicited and mismatched invitations share one message")
  func unsolicitedAndMismatchedShareMessage() async {
    let invitation = Self.connectionInvitation(inviteId: "invite-123")
    for reason in [InvitationRejectionReason.unknownNonce, .didMismatch] {
      manager.showAcceptInvitationModal(invitation)
      stubAccept(.rejected(reason: reason))

      manager.acceptInvitation()
      await advanceUntilIdle(manager)

      // Indistinguishable on purpose: telling them apart would say which DIDs are live.
      #expect(manager.acceptInvitationModalState.error == .inviteErrorNoLongerValid)
    }
  }

  @Test("acceptInvitation shows loading state during operation")
  func acceptShowsLoading() async {
    manager.showAcceptInvitationModal(Self.connectionInvitation(inviteId: "invite-123"))
    stubAccept(.success(conversationId: "connection-456"))

    manager.acceptInvitation()

    let loading = manager.acceptInvitationModalState
    #expect(loading.isLoading)
    #expect(loading.error == nil)

    await advanceUntilIdle(manager)
    #expect(!manager.acceptInvitationModalState.isVisible)
  }

  @Test("a second accept while the first is in flight is ignored")
  func secondAcceptIgnored() async {
    manager.showAcceptInvitationModal(Self.connectionInvitation())
    let done = deferredAccept()
    manager.acceptInvitation()
    await waitForAccepts(1)

    manager.acceptInvitation()
    await settle()

    #expect(acceptCalls == 1)
    #expect(manager.acceptInvitationModalState.isLoading)

    done.complete(.success(conversationId: Self.conversationId))
    await advanceUntilIdle(manager)
    #expect(!manager.acceptInvitationModalState.isVisible)
    #expect(acceptCalls == 1)
  }

  @Test("accept can be retried once a failed accept has come back")
  func retryAfterFailure() async {
    manager.showAcceptInvitationModal(Self.connectionInvitation())
    stubAccept(.failed(message: "socket closed"))
    manager.acceptInvitation()
    await advanceUntilIdle(manager)

    manager.acceptInvitation()
    await advanceUntilIdle(manager)

    #expect(acceptCalls == 2)
  }

  @Test("should keep the modal open and loading when it is dismissed during an accept")
  func dismissDuringAcceptKeepsModal() async {
    let invitation = Self.connectionInvitation()
    manager.showAcceptInvitationModal(invitation)
    let done = deferredAccept()
    manager.acceptInvitation()
    await waitForAccepts(1)

    // Ignore, a swipe and a tap outside all land here.
    manager.ignoreInvitation()

    let during = manager.acceptInvitationModalState
    #expect(during.isVisible)
    #expect(during.isLoading)
    #expect(during.invitation == invitation)

    done.complete(.failed(message: "INVITE-ACCEPT not confirmed by the mediator"))
    await advanceUntilIdle(manager)
    let after = manager.acceptInvitationModalState
    #expect(after.isVisible)
    #expect(after.invitation == invitation)
    #expect(after.error == .inviteErrorAcceptFailed)

    manager.ignoreInvitation()
    #expect(!manager.acceptInvitationModalState.isVisible)
  }

  @Test(
    "should open the chat when a dismissed accept goes through, since the dismissal was refused")
  func refusedDismissalOpensChat() async {
    manager.showAcceptInvitationModal(Self.connectionInvitation())
    let done = deferredAccept()
    manager.acceptInvitation()
    await waitForAccepts(1)
    manager.ignoreInvitation()

    done.complete(.success(conversationId: Self.conversationId))
    await advanceUntilIdle(manager)

    #expect(!manager.acceptInvitationModalState.isVisible)
    #expect(navigation.navigatedRoutes == ["chat/\(Self.conversationId)"])
  }

  /// Android's use case lets an `Error` through (Navia over JNA); iOS's catches every error, and
  /// what ends an accept without a result is its use case failing to build, as before the PIN.
  @Test("should release the modal when the accept ends on an Error the use case did not catch")
  func releaseOnUncaughtError() async {
    let invitation = Self.connectionInvitation()
    let failing = Self.managerOver(
      FakeSessionState(authenticated: true), invites: invites, groups: groups, users: users,
      socket: socket, navigation: navigation, resolved: resolved, recording: false,
      acceptBuildFails: true)
    failing.showAcceptInvitationModal(invitation)

    failing.acceptInvitation()
    await advanceUntilIdle(failing)

    let state = failing.acceptInvitationModalState
    #expect(state.isVisible)
    #expect(state.invitation == invitation)
    #expect(!state.isLoading, "A modal left loading can never be dismissed")
    #expect(state.error == .inviteErrorAcceptFailed)

    failing.acceptInvitation()
    await advanceUntilIdle(failing)
    #expect(failing.acceptInvitationModalState.error == .inviteErrorAcceptFailed)
    failing.ignoreInvitation()
    #expect(!failing.acceptInvitationModalState.isVisible)
  }

  @Test("should release the modal when the accept ends on a cancellation")
  func releaseOnCancellation() async {
    manager.showAcceptInvitationModal(Self.connectionInvitation())
    invites.stub { $0.acceptInvitation = { _ in throw CancellationError() } }

    manager.acceptInvitation()
    await advanceUntilIdle(manager)

    let state = manager.acceptInvitationModalState
    #expect(!state.isLoading)
    #expect(state.error == .inviteErrorAcceptFailed)
    manager.ignoreInvitation()
    #expect(!manager.acceptInvitationModalState.isVisible)
  }

  @Test("should hold a second invitation back until the accept in flight settles")
  func holdSecondInvitation() async {
    let first = Self.connectionInvitation()
    var second = Self.connectionInvitation(inviteId: "invite-456")
    second.senderName = "Ana Ivic"
    second.senderDid = "did:example:ana"
    manager.showAcceptInvitationModal(first)
    let done = deferredAccept()
    manager.acceptInvitation()
    await waitForAccepts(1)

    manager.showAcceptInvitationModal(second)
    #expect(manager.acceptInvitationModalState.invitation == first)

    done.complete(.success(conversationId: Self.conversationId))
    await advanceUntilIdle(manager)
    let state = manager.acceptInvitationModalState
    #expect(state.isVisible)
    #expect(state.invitation == second)
    #expect(!state.isLoading)
    #expect(state.error == nil)
    #expect(state.profileInitials == "AI")
    #expect(navigation.navigatedRoutes == ["chat/\(Self.conversationId)"])
  }

  @Test("should show a failed accept on its own invitation when another one arrived meanwhile")
  func failedAcceptStaysOnItsInvitation() async {
    let first = Self.connectionInvitation()
    let second = Self.connectionInvitation(inviteId: "invite-456")
    manager.showAcceptInvitationModal(first)
    let done = deferredAccept()
    manager.acceptInvitation()
    await waitForAccepts(1)
    manager.showAcceptInvitationModal(second)

    done.complete(.failed(message: "INVITE-ACCEPT not confirmed by the mediator"))
    await advanceUntilIdle(manager)

    let state = manager.acceptInvitationModalState
    #expect(state.invitation == first)
    #expect(state.error == .inviteErrorAcceptFailed)

    manager.ignoreInvitation()
    #expect(manager.acceptInvitationModalState.invitation == second)
  }

  @Test("should drop a second scan of the same code once the first scan's accept went through")
  func dropSecondScan() async {
    // Two INVITEs of one code: one nonce, two sender DIDs.
    let firstScan = Self.connectionInvitation()
    var secondScan = firstScan
    secondScan.senderDid = "did:example:jacob-second-scan"
    manager.showAcceptInvitationModal(firstScan)
    let done = deferredAccept()
    manager.acceptInvitation()
    await waitForAccepts(1)
    manager.showAcceptInvitationModal(secondScan)

    done.complete(.success(conversationId: Self.conversationId))
    await advanceUntilIdle(manager)

    // Its nonce is burned: it could only fail.
    #expect(!manager.acceptInvitationModalState.isVisible)
  }

  @Test("should not queue an invitation that is already on screen")
  func noQueueForInvitationOnScreen() {
    let invitation = Self.connectionInvitation()
    manager.showAcceptInvitationModal(invitation)

    manager.showAcceptInvitationModal(invitation)
    manager.hideAcceptInvitationModal()

    #expect(!manager.acceptInvitationModalState.isVisible)
  }

  @Test("ignoreInvitation hides modal")
  func ignoreHides() {
    manager.showAcceptInvitationModal(Self.connectionInvitation(inviteId: "invite-123"))

    manager.ignoreInvitation()

    #expect(!manager.acceptInvitationModalState.isVisible)
  }

  @Test("acceptInvitation with no invitation does nothing")
  func acceptWithoutInvitation() async {
    let initial = manager.acceptInvitationModalState
    #expect(initial.invitation == nil)

    manager.acceptInvitation()
    await advanceUntilIdle(manager)

    #expect(manager.acceptInvitationModalState == initial)
  }

  @Test("generateInitials works correctly for accept invitation modal")
  func generateInitialsForAccept() {
    let cases = [
      ("Jacob Jones", "JJ"), ("Alice", "AL"), ("B", "B"), ("John Middle Smith", "JM"),
      ("jane doe", "JD"), ("  Spaced  Name  ", "SN"), ("", ""), ("   ", ""),
    ]
    for (senderName, expected) in cases {
      var invitation = Self.connectionInvitation(inviteId: "invite-test")
      invitation.senderName = senderName
      manager.showAcceptInvitationModal(invitation)

      #expect(
        manager.acceptInvitationModalState.profileInitials == expected,
        "Initials for '\(senderName)'")

      manager.hideAcceptInvitationModal()
    }
  }

  @Test("should hop the announcement of an active connection onto the main actor")
  func announceFromSocket() async {
    let confirmations = manager.transientMessages()
    let prompter: any InvitationPrompter = manager

    await Task.detached { prompter.announceConnectionActive() }.value

    var iterator = confirmations.makeAsyncIterator()
    #expect(await iterator.next() == .inviteConnectionActive)
  }

  @Test("the contact-exists modal offers 'verified in person' only to a scan that gives it")
  func contactExistsOffersVerification() async {
    var verified = 0
    manager.showContactExistsModal(
      conversationId: "chat", contactName: "Sara", verifyInPerson: { verified += 1 })
    #expect(manager.contactExistsModalState.canVerify)

    manager.confirmVerifiedInPerson()
    await advanceUntilIdle(manager)

    #expect(verified == 1)
    #expect(!manager.contactExistsModalState.isVisible)

    manager.showContactExistsModal(conversationId: "chat", contactName: "Sara")
    #expect(!manager.contactExistsModalState.canVerify)
  }
}

/// A `QrCodeRenderer` no test of the modal host reaches.
struct FailingQrCodeRenderer: QrCodeRenderer {
  func render(content: String, sizePixels: Int) throws -> CGImage {
    throw TestFailure("no QR rendering in these tests")
  }
}

/// A linked device's relay at Maximum: the main device keeps every ask to itself.
private struct MainKeepsEverything: CodeRelay {
  func isLinked() async -> Bool { true }
  func take(words: String) async -> CodeRelayAnswer { .mainOnly }
  func showCode() async -> CodeRelayShown { .mainOnly }
  func createGroup(name: String) async -> CodeRelayAnswer { .mainOnly }
  func acceptGroup(_ invite: IncomingGroupInvite) async -> CodeRelayAnswer { .mainOnly }
}
