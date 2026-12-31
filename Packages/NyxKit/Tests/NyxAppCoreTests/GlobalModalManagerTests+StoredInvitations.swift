import CoreGraphics
import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxAppCore

/// The tests of `GlobalModalManagerTests` on stored invitations; group creation; incoming group invites; before the PIN; fixtures.
extension GlobalModalManagerTests {
  // MARK: - Stored invitations

  /// Stores `invitation` the way the handler does, as the stored row the sheet reads.
  func store(_ invitation: ConnectionInvitation) async throws {
    #expect(try await invites.storePendingInvitation(invitation))
  }

  @Test("should show a stored invitation without the handler prompting")
  func storedInvitationIsShown() async throws {
    let invitation = Self.connectionInvitation()

    try await store(invitation)

    #expect(await waitUntil { manager.acceptInvitationModalState.invitation == invitation })
  }

  @Test("should show an invitation stored before the PIN once the session opens")
  func storedInvitationSurvivesARestart() async throws {
    let invitation = Self.connectionInvitation()
    try await store(invitation)
    let session = FakeSessionState(authenticated: false)
    let locked = startedManager(session)
    await settle()
    #expect(!locked.acceptInvitationModalState.isVisible)

    session.authenticated.value = true

    #expect(await waitUntil { locked.acceptInvitationModalState.invitation == invitation })
  }

  @Test("should remove the stored invitation when the user ignores it")
  func ignoreRemovesTheStoredRow() async throws {
    let invitation = Self.connectionInvitation()
    try await store(invitation)
    #expect(await waitUntil { manager.acceptInvitationModalState.invitation == invitation })

    manager.ignoreInvitation()

    #expect(
      await waitUntil {
        invites.calls.contains(
          .removePendingInvitation(inviteId: invitation.inviteId, senderDid: invitation.senderDid))
      })
    #expect(!manager.acceptInvitationModalState.isVisible)
  }

  @Test("should not bring an ignored invitation back with the stream that still lists it")
  func ignoredInvitationStaysGone() async throws {
    let invitation = Self.connectionInvitation()
    try await store(invitation)
    #expect(await waitUntil { manager.acceptInvitationModalState.invitation == invitation })
    manager.ignoreInvitation()

    // The stream that reported the row lists the same scan again
    manager.showAcceptInvitationModal(invitation)

    #expect(!manager.acceptInvitationModalState.isVisible)
  }

  @Test("should still offer a second scan of one code after the first was ignored")
  func ignoreIsKeyedByNonceAndSender() async throws {
    let first = Self.connectionInvitation()
    var second = Self.connectionInvitation()
    second.senderDid = "did:example:mallory"
    manager.showAcceptInvitationModal(first)
    manager.ignoreInvitation()

    manager.showAcceptInvitationModal(second)

    #expect(manager.acceptInvitationModalState.invitation == second)
  }

  @Test("should refuse every other scan of a code once one was accepted")
  func acceptedNonceHidesTheOtherScans() async {
    manager.showAcceptInvitationModal(Self.connectionInvitation())
    stubAccept(.success(conversationId: Self.conversationId))
    manager.acceptInvitation()
    await advanceUntilIdle(manager)
    var other = Self.connectionInvitation()
    other.senderDid = "did:example:mallory"

    manager.showAcceptInvitationModal(other)

    #expect(!manager.acceptInvitationModalState.isVisible)
  }

  // MARK: - Group creation

  @Test("should navigate to the member picker when a group is created")
  func createGroupNavigates() async {
    groups.stub { $0.createGroup = { _ in .success(Self.groupConversation()) } }
    manager.showCreateGroupModal()
    manager.updateGroupName("Weekend plans")

    manager.createGroup()
    await advanceUntilIdle(manager)

    // A fresh group has one member, so the picker comes before the chat.
    #expect(navigation.navigatedRoutes == ["group_members/\(Self.groupId)"])
    #expect(!manager.createGroupModalState.isVisible)
    #expect(groups.calls.contains(.createGroup(groupName: "Weekend plans")))
  }

  @Test("should show a localized error and stay open when group creation fails")
  func createGroupFails() async {
    groups.stub { $0.createGroup = { _ in .error(.generalError(message: "mediator down")) } }
    manager.showCreateGroupModal()
    manager.updateGroupName("Weekend plans")

    manager.createGroup()
    await advanceUntilIdle(manager)

    let state = manager.createGroupModalState
    #expect(state.isVisible, "Modal stays open so the user can retry")
    #expect(!state.isLoading)
    #expect(state.error == .createGroupErrorFailed)
    #expect(navigation.events.isEmpty)
  }

  @Test("should say group creation needs a connection when the socket is down")
  func createGroupNeedsConnection() async {
    socket.connected = false
    manager.showCreateGroupModal()
    manager.updateGroupName("Weekend plans")

    manager.createGroup()
    await advanceUntilIdle(manager)

    #expect(manager.createGroupModalState.error == .errorNeedsConnection)
    #expect(!groups.calls.contains { if case .createGroup = $0 { true } else { false } })
  }

  @Test("should reject a blank group name without calling the use case")
  func createGroupBlankName() async {
    manager.showCreateGroupModal()

    manager.createGroup()
    await advanceUntilIdle(manager)

    #expect(manager.createGroupModalState.error == .createGroupErrorNameRequired)
    #expect(!groups.calls.contains { if case .createGroup = $0 { true } else { false } })
  }

  @Test("should create one group for taps on Create while it is being created")
  func createGroupOnceWhileLoading() async {
    let done = Deferred<AppResult<Conversation>>()
    groups.stub { $0.createGroup = { _ in (try? await done.await()) ?? .loading } }
    manager.showCreateGroupModal()
    manager.updateGroupName("Weekend plans")

    manager.createGroup()
    manager.createGroup()
    manager.createGroup()
    done.complete(.success(Self.groupConversation()))
    await advanceUntilIdle(manager)

    #expect(groups.calls.filter { $0 == .createGroup(groupName: "Weekend plans") }.count == 1)
    #expect(navigation.navigatedRoutes == ["group_members/\(Self.groupId)"])
  }

  // MARK: - Incoming group invites

  @Test("should show the first pending invite once the user is authenticated")
  func showFirstPendingInvite() async {
    let pending = manager(pendingInvites: [
      Self.incomingInvite(), Self.incomingInvite(id: "invite-2"),
    ])

    #expect(await waitUntil { pending.groupInviteModalState.isVisible })
    let state = pending.groupInviteModalState
    #expect(state.inviteId == Self.inviteId)
    #expect(state.invite?.groupName == "Weekend plans")
  }

  @Test("should hold a pending invite back until setup is complete")
  func holdInviteUntilSetupComplete() async {
    let pending = manager(pendingInvites: [Self.incomingInvite()], setupCompleted: false)

    #expect(await waitUntil { pending.isSessionOpen == false })
    await settle()

    // An invite must not interrupt onboarding.
    #expect(!pending.groupInviteModalState.isVisible)
  }

  @Test("should navigate to the group chat when an invite is accepted")
  func acceptGroupInviteNavigates() async {
    groups.stub { $0.acceptIncomingInvite = { _, _ in .success(Self.groupId) } }
    let pending = manager(pendingInvites: [Self.incomingInvite()])
    #expect(await waitUntil { pending.groupInviteModalState.isVisible })

    pending.acceptGroupInvite()
    await advanceUntilIdle(pending)

    #expect(
      groups.calls.contains {
        if case .acceptIncomingInvite(let id, _) = $0 { id == Self.inviteId } else { false }
      })
    #expect(navigation.navigatedRoutes == ["chat/\(Self.groupId)"])
    #expect(!pending.groupInviteModalState.isVisible)
  }

  @Test("an open invite sheet leaves its invite once it is answered elsewhere")
  func inviteSheetFollowsItsInvite() async {
    // Each watch gets a stream of its own; the list is fed to the one open now. Not through
    // `groups`, which the manager `init` builds watches too and could take the stream over
    let watch = OSAllocatedUnfairLock<
      AsyncThrowingStream<[IncomingGroupInvite], any Error>.Continuation?
    >(initialState: nil)
    pendingQueries.stub {
      $0.getPendingIncomingInvites = {
        AsyncThrowingStream { feed in watch.withLock { $0 = feed } }
      }
    }
    func list(_ invites: [IncomingGroupInvite]) {
      _ = watch.withLock { $0?.yield(invites) }
    }
    let pending = startedManager(
      FakeSessionState(authenticated: true, setupCompleted: true), pendingInvites: pendingQueries)
    let first = Self.incomingInvite(id: "first", receivedAt: 2)
    let second = Self.incomingInvite(id: "second", receivedAt: 1)
    #expect(await waitUntil { watch.withLock { $0 != nil } })
    list([first, second])
    #expect(await waitUntil { pending.groupInviteModalState.inviteId == "first" })

    list([second])
    #expect(await waitUntil { pending.groupInviteModalState.inviteId == "second" })

    list([])
    #expect(await waitUntil { !pending.groupInviteModalState.isVisible })
  }

  @Test("should show a localized error and stay open when accepting an invite fails")
  func acceptGroupInviteFails() async {
    groups.stub {
      $0.acceptIncomingInvite = { _, _ in .error(.generalError(message: "mediator refused the DID"))
      }
    }
    let pending = manager(pendingInvites: [Self.incomingInvite()])
    #expect(await waitUntil { pending.groupInviteModalState.isVisible })

    pending.acceptGroupInvite()
    await advanceUntilIdle(pending)

    let state = pending.groupInviteModalState
    #expect(state.isVisible, "Modal stays open so the user can retry")
    #expect(!state.isLoading)
    #expect(state.error == .groupInviteErrorAcceptFailed)
    #expect(navigation.events.isEmpty)
  }

  @Test("should say accepting an invite needs a connection when the socket is down")
  func acceptGroupInviteNeedsConnection() async {
    let pending = manager(pendingInvites: [Self.incomingInvite()])
    #expect(await waitUntil { pending.groupInviteModalState.isVisible })
    socket.connected = false

    pending.acceptGroupInvite()
    await advanceUntilIdle(pending)

    let state = pending.groupInviteModalState
    #expect(state.isVisible)
    #expect(state.error == .errorNeedsConnection)
    #expect(!groups.calls.contains { if case .acceptIncomingInvite = $0 { true } else { false } })
  }

  @Test("should reject the invite and close the modal when it is ignored")
  func rejectGroupInvite() async {
    groups.stub { $0.rejectIncomingInvite = { _ in .success(()) } }
    let pending = manager(pendingInvites: [Self.incomingInvite()])
    #expect(await waitUntil { pending.groupInviteModalState.isVisible })

    pending.rejectGroupInvite()
    await advanceUntilIdle(pending)

    #expect(groups.calls.contains(.rejectIncomingInvite(inviteId: Self.inviteId)))
    let state = pending.groupInviteModalState
    #expect(!state.isVisible)
    #expect(state.invite == nil)
    #expect(navigation.events.isEmpty)
  }

  @Test("should close the invite for this run without declining it when it is dismissed")
  func dismissGroupInvite() async {
    let (stream, continuation) = AsyncThrowingStream.makeStream(of: [IncomingGroupInvite].self)
    pendingQueries.stub { $0.getPendingIncomingInvites = { stream } }
    continuation.yield([Self.incomingInvite()])
    let pending = startedManager(
      FakeSessionState(authenticated: true), pendingInvites: pendingQueries)
    #expect(await waitUntil { pending.groupInviteModalState.isVisible })

    pending.dismissGroupInvite()
    await advanceUntilIdle(pending)
    continuation.yield([Self.incomingInvite()])
    await settle()

    #expect(!pending.groupInviteModalState.isVisible)
    #expect(!groups.calls.contains(.rejectIncomingInvite(inviteId: Self.inviteId)))
  }

  @Test("should not reopen an invite the user has already ignored")
  func noReopenAfterReject() async {
    // The stream keeps listing the invite until the rejection reaches the database. It is the
    // query of this manager only: the one `init` built follows `groups` and would read it too.
    groups.stub { $0.rejectIncomingInvite = { _ in .success(()) } }
    let (stream, continuation) = AsyncThrowingStream.makeStream(of: [IncomingGroupInvite].self)
    pendingQueries.stub { $0.getPendingIncomingInvites = { stream } }
    continuation.yield([Self.incomingInvite()])
    let pending = startedManager(
      FakeSessionState(authenticated: true), pendingInvites: pendingQueries)
    #expect(await waitUntil { pending.groupInviteModalState.isVisible })

    pending.rejectGroupInvite()
    await advanceUntilIdle(pending)
    continuation.yield([Self.incomingInvite()])
    await settle()

    #expect(!pending.groupInviteModalState.isVisible)
  }

  @Test("should show an ignored invite again when its inviter sends it again")
  func reshowAfterResend() async {
    groups.stub { $0.rejectIncomingInvite = { _ in .success(()) } }
    let (stream, continuation) = AsyncThrowingStream.makeStream(of: [IncomingGroupInvite].self)
    pendingQueries.stub { $0.getPendingIncomingInvites = { stream } }
    continuation.yield([Self.incomingInvite()])
    let pending = startedManager(
      FakeSessionState(authenticated: true), pendingInvites: pendingQueries)
    #expect(await waitUntil { pending.groupInviteModalState.isVisible })
    pending.rejectGroupInvite()
    await advanceUntilIdle(pending)
    continuation.yield([])
    await settle()

    // The resend takes the same row back, arrived anew
    continuation.yield([Self.incomingInvite(receivedAt: 90_000)])

    #expect(await waitUntil { pending.groupInviteModalState.isVisible })
    #expect(pending.groupInviteModalState.inviteId == Self.inviteId)
  }

  // MARK: - Before the PIN

  @Test("should resolve no use case and query no pending invite before the session is open")
  func nothingBeforeSession() async {
    // The login screen of a returning user, where the root view builds the manager.
    let session = FakeSessionState(authenticated: false)

    let recording = startedManager(session, recording: true, pendingInvites: pendingQueries)
    #expect(await waitUntil { recording.isSessionOpen == false })
    await settle()

    // Nothing that reaches the database was built or asked.
    #expect(resolved.all.isEmpty)
    #expect(!pendingQueries.calls.contains(.getPendingIncomingInvites))
  }

  @Test("should query pending invites only while the session is open")
  func queryOnlyWhileOpen() async {
    let session = FakeSessionState(authenticated: false)
    let events = NameLog()
    pendingQueries.stub {
      $0.getPendingIncomingInvites = {
        events.record("query")
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: [IncomingGroupInvite].self)
        continuation.onTermination = { _ in events.record("end") }
        return stream
      }
    }
    let watching = startedManager(session, pendingInvites: pendingQueries)
    #expect(await waitUntil { watching.isSessionOpen == false })
    #expect(events.all.isEmpty)

    // The PIN opens the session.
    session.authenticated.value = true
    #expect(await waitUntil { events.all == ["query"] })

    // The lock closes it, and the query ends with it.
    session.authenticated.value = false
    #expect(await waitUntil { events.all == ["query", "end"] })
  }

  @Test("should show a pending invite once the PIN opens the session")
  func showInviteAfterPin() async {
    let session = FakeSessionState(authenticated: false)
    pendingQueries.stub {
      $0.getPendingIncomingInvites = { TestStreams.of([Self.incomingInvite()]) }
    }
    let watching = startedManager(session, pendingInvites: pendingQueries)
    #expect(await waitUntil { watching.isSessionOpen == false })
    #expect(!watching.groupInviteModalState.isVisible)

    session.authenticated.value = true

    #expect(await waitUntil { watching.groupInviteModalState.isVisible })
    #expect(watching.groupInviteModalState.inviteId == Self.inviteId)
  }

  @Test("should query again in the next session after a query failed")
  func queryAgainAfterFailure() async {
    // The first session's query fails.
    let session = FakeSessionState(authenticated: true)
    let queries = NameLog()
    pendingQueries.stub {
      $0.getPendingIncomingInvites = {
        queries.record("query")
        return queries.all.count == 1
          ? TestStreams.failing(TestFailure("database closed"))
          : TestStreams.of([Self.incomingInvite()])
      }
    }
    let watching = startedManager(session, pendingInvites: pendingQueries)
    #expect(await waitUntil { queries.all.count == 1 })
    await settle()
    #expect(!watching.groupInviteModalState.isVisible)

    // The session closes and the next PIN opens another.
    session.authenticated.value = false
    #expect(await waitUntil { watching.isSessionOpen == false })
    session.authenticated.value = true

    #expect(await waitUntil { watching.groupInviteModalState.isVisible })
    #expect(queries.all.count == 2)
  }

  // MARK: - Fixtures

  /// A started manager over a session that is open unless a test says otherwise, whose
  /// pending-invite stream lists `pendingInvites`.
  func manager(
    pendingInvites: [IncomingGroupInvite], authenticated: Bool = true, setupCompleted: Bool = true
  ) -> GlobalModalManager {
    groups.stub { $0.getPendingIncomingInvites = { TestStreams.of(pendingInvites) } }
    return startedManager(
      FakeSessionState(authenticated: authenticated, setupCompleted: setupCompleted))
  }

  func startedManager(
    _ session: FakeSessionState, recording: Bool = false, pendingInvites: FakeGroupRepository? = nil
  ) -> GlobalModalManager {
    let manager = Self.managerOver(
      session, invites: invites, groups: groups, users: users, socket: socket,
      navigation: navigation, resolved: resolved, recording: recording,
      pendingInvites: pendingInvites)
    manager.start()
    return manager
  }

  /// A manager whose use cases run over the fakes, each built by a closure that records its name
  /// in `resolved` when `recording` is set.
  static func managerOver(
    _ session: FakeSessionState,
    invites: FakeInviteRepository,
    groups: FakeGroupRepository,
    users: FakeUserRepository,
    socket: FakeWebSocketRepository,
    navigation: RecordingNavigationHandler,
    resolved: NameLog,
    recording: Bool,
    acceptBuildFails: Bool = false,
    pendingInvites: FakeGroupRepository? = nil,
    relay: (any CodeRelay)? = nil
  ) -> GlobalModalManager {
    let pendingInvites = pendingInvites ?? groups
    let requireConnection = RequireConnectionUseCase(webSocketRepository: socket)
    @Sendable func built<T>(_ name: String, _ make: @escaping @Sendable () -> T)
      -> @Sendable ()
      throws -> T
    {
      {
        if recording { resolved.record(name) }
        return make()
      }
    }
    let useCases = GlobalModalUseCases(
      acceptInvitation: {
        if recording { resolved.record("acceptInvitation") }
        if acceptBuildFails { throw KeyGateClosedError(site: .databasePassphrase) }
        return AcceptInvitationUseCase(
          inviteRepository: invites)
      },
      generateInviteQrCode: built("generateInviteQrCode") {
        GenerateInviteQrCodeWithRetryUseCase(
          inviteRepository: invites, qrCodeRenderer: FailingQrCodeRenderer(),
          requireConnection: requireConnection, relay: relay)
      },
      createGroup: built("createGroup") {
        CreateGroupUseCase(groupRepository: groups, requireConnection: requireConnection)
      },
      acceptGroupInvite: built("acceptGroupInvite") {
        AcceptGroupInviteUseCase(
          groupRepository: groups, userRepository: users, requireConnection: requireConnection)
      },
      rejectGroupInvite: built("rejectGroupInvite") {
        RejectGroupInviteUseCase(groupRepository: groups)
      },
      getPendingGroupInvites: built("getPendingGroupInvites") {
        GetPendingGroupInvitesUseCase(groupRepository: pendingInvites)
      },
      observePendingInvitations: built("observePendingInvitations") {
        ObservePendingInvitationsUseCase(inviteRepository: invites)
      },
      dismissPendingInvitation: built("dismissPendingInvitation") {
        DismissPendingInvitationUseCase(inviteRepository: invites)
      },
      relay: { relay })
    return GlobalModalManager(useCases: useCases, session: session, navigationHandler: navigation)
  }

  var acceptCalls: Int {
    invites.calls.filter { if case .acceptInvitation = $0 { true } else { false } }.count
  }

  func waitForAccepts(_ count: Int) async {
    #expect(await waitUntil { acceptCalls == count })
  }

  func stubAccept(_ result: AcceptInvitationResult) {
    invites.stub { $0.acceptInvitation = { _ in result } }
  }

  /// An accept that waits for the test to hand it its result.
  func deferredAccept() -> Deferred<AcceptInvitationResult> {
    let done = Deferred<AcceptInvitationResult>()
    invites.stub { $0.acceptInvitation = { _ in try await done.await() } }
    return done
  }

  nonisolated static func connectionInvitation(inviteId: String = "invite-123")
    -> ConnectionInvitation
  {
    ConnectionInvitation(
      inviteId: inviteId, senderName: "Jacob Jones", senderDid: "did:example:jacob",
      receiverDid: "did:example:sara", timestamp: 1_700_000_000_000)
  }

  nonisolated static func incomingInvite(id: String = inviteId, receivedAt: Int64 = 0)
    -> IncomingGroupInvite
  {
    IncomingGroupInvite(
      groupId: groupId, inviterGroupDid: "did:example:inviter-group",
      inviterPairwiseDid: "did:example:inviter", inviterName: "Jacob Jones", nonce: "nonce-1",
      receivedAt: receivedAt, id: id, groupName: "Weekend plans")
  }

  nonisolated static func groupConversation() -> Conversation {
    Conversation(
      id: groupId, name: "Weekend plans", participants: [], lastMessage: nil, unreadCount: 0,
      isPinned: false, createdAt: 0, updatedAt: 0, type: .group, status: .active,
      avatarUrl: nil)
  }
}
