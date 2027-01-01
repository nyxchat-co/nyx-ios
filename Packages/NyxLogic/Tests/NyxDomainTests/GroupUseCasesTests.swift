import Foundation
import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `AcceptGroupInviteUseCase`: nyx-android's `AcceptGroupInviteUseCaseTest`.
///
/// The display name is resolved here rather than passed in by the UI: the caller has no localized
/// default worth broadcasting, and the old "User" placeholder meant every member of a group could
/// end up with the same name.
///
/// Android's use case answers a `kotlin.Result`, whose failure is an `IllegalArgumentException`
/// for a blank invite id; iOS's answers an `AppResult`, with an `AppError.validationError`.
struct AcceptGroupInviteUseCaseTests {
  private static let inviteId = "invite-uuid-1"
  private static let groupId = "group-uuid-1"

  private let groupRepository = FakeGroupRepository()
  private let userRepository = FakeUserRepository()
  private let socket = FakeWebSocketRepository(connected: true)

  private var useCase: AcceptGroupInviteUseCase {
    AcceptGroupInviteUseCase(
      groupRepository: groupRepository, userRepository: userRepository,
      requireConnection: RequireConnectionUseCase(webSocketRepository: socket))
  }

  private func givenProfile(_ displayName: String?) {
    let user = displayName.map(Self.user)
    userRepository.stub { stubs in stubs.getCurrentUser = { user } }
  }

  private func givenAccepted(_ answer: AppResult<String> = .success(Self.groupId)) {
    groupRepository.stub { stubs in stubs.acceptIncomingInvite = { _, _ in answer } }
  }

  @Test("should accept with the display name from the user profile")
  func profileName() async throws {
    givenProfile("Bobo")
    givenAccepted()

    let result = try await useCase(inviteId: Self.inviteId)

    // The group conversation id comes back, which is what the UI navigates to.
    #expect(result.value == Self.groupId)
    #expect(
      groupRepository.calls == [
        .acceptIncomingInvite(inviteId: Self.inviteId, ourDisplayName: "Bobo")
      ])
  }

  @Test("should trim the profile display name before sharing it with the group")
  func trimsName() async throws {
    givenProfile("  Bobo  ")
    givenAccepted()

    _ = try await useCase(inviteId: Self.inviteId)

    #expect(
      groupRepository.calls == [
        .acceptIncomingInvite(inviteId: Self.inviteId, ourDisplayName: "Bobo")
      ])
  }

  @Test("should accept with a blank name when no profile exists")
  func noProfile() async throws {
    // No stored profile: peers fall back to the DID tail rather than a placeholder.
    givenProfile(nil)
    givenAccepted()

    let result = try await useCase(inviteId: Self.inviteId)

    #expect(result.value != nil)
    #expect(
      groupRepository.calls == [.acceptIncomingInvite(inviteId: Self.inviteId, ourDisplayName: "")])
  }

  @Test("should accept with a blank name when reading the profile throws")
  func profileReadThrows() async throws {
    // A profile read that blows up: a name is not worth failing an accept over.
    userRepository.stub { stubs in stubs.getCurrentUser = { throw TestFailure("keystore locked") } }
    givenAccepted()

    let result = try await useCase(inviteId: Self.inviteId)

    #expect(result.value != nil)
    #expect(
      groupRepository.calls == [.acceptIncomingInvite(inviteId: Self.inviteId, ourDisplayName: "")])
  }

  @Test("should reject a blank invite id without touching the repository")
  func blankInviteId() async throws {
    let result = try await useCase(inviteId: "   ")

    // The profile is not even read.
    guard case .error(let error) = result else {
      Issue.record("Expected a failure but was \(result)")
      return
    }
    #expect(error.kind == .validationError)
    #expect(groupRepository.calls.isEmpty)
    #expect(userRepository.calls.isEmpty)
  }

  @Test("should refuse with no connection, before a group DID is minted")
  func noConnection() async throws {
    socket.stub { $0.awaitConnected = { _ in false } }

    let result = try await useCase(inviteId: Self.inviteId)

    #expect(result.isSocketNotConnected)
    #expect(groupRepository.calls.isEmpty)
    #expect(userRepository.calls.isEmpty)
  }

  @Test("should propagate a repository failure")
  func repositoryFailure() async throws {
    // The mediator never ACKed our new group DID.
    givenProfile("Bobo")
    givenAccepted(.error(.networkError(message: "Timeout waiting for server ACK")))

    let result = try await useCase(inviteId: Self.inviteId)

    guard case .error(let error) = result else {
      Issue.record("Expected a failure but was \(result)")
      return
    }
    #expect(error.message == "Timeout waiting for server ACK")
  }

  @Test("should rethrow a cancellation of the profile read")
  func cancelledProfileRead() async {
    // The invite sheet closes while the profile is read.
    userRepository.stub { stubs in stubs.getCurrentUser = { throw CancellationError() } }

    await #expect(throws: CancellationError.self) {
      _ = try await useCase(inviteId: Self.inviteId)
    }
    #expect(groupRepository.calls.isEmpty)
  }

  private static func user(_ displayName: String) -> User {
    User(displayName: displayName, avatar: nil, biometricsEnabled: false)
  }
}

/// Creating a group and inviting to one need the mediator: with no socket they fail fast, with
/// the repository untouched. nyx-android's `NetworkOnlyGroupUseCasesTest`.
struct NetworkOnlyGroupUseCasesTests {
  private let groupRepository = FakeGroupRepository()
  private let socket = FakeWebSocketRepository(connected: false)

  private var requireConnection: RequireConnectionUseCase {
    RequireConnectionUseCase(webSocketRepository: socket)
  }

  @Test("should refuse to create a group with no connection, before a DID is minted")
  func createGroup() async {
    let result = await CreateGroupUseCase(
      groupRepository: groupRepository, requireConnection: requireConnection)(groupName: "Friends")

    #expect(result.isSocketNotConnected)
    #expect(groupRepository.calls.isEmpty)
  }

  @Test("should refuse to send a group invite with no connection")
  func sendInvite() async {
    let result = await SendGroupInviteUseCase(
      groupRepository: groupRepository, requireConnection: requireConnection)(
        groupId: "group-1", contactPairwiseDid: "did:key:zContact", contactName: "Ana")

    #expect(result.isSocketNotConnected)
    #expect(groupRepository.calls.isEmpty)
  }

  @Test(
    "a linked device has the main device send a group invite, and says what came of it",
    arguments: [
      (CodeRelayAnswer.taken, GroupFailure.doneOnMainDevice), (.mainAway, .mainDeviceAway),
      (.outdated, .mainDeviceOutdated), (.refused, .unexpectedResult),
      (.mainOnly, .inviteOnMainDevice), (.clocksDiffer, .deviceClocksDiffer),
    ])
  func inviteFromALinkedDevice(answer: CodeRelayAnswer, failure: GroupFailure) async {
    let result = await SendGroupInviteUseCase(
      groupRepository: groupRepository,
      requireConnection: RequireConnectionUseCase(
        webSocketRepository: FakeWebSocketRepository(connected: true)),
      relay: LinkedDevice(answer: answer))(
        groupId: "group-1", contactPairwiseDid: "did:key:zContact", contactName: "Ana")

    #expect(result.groupFailure == failure)
    #expect(groupRepository.calls.isEmpty)
  }
}

private struct LinkedDevice: CodeRelay {
  let answer: CodeRelayAnswer

  func isLinked() async -> Bool { true }
  func take(words: String) async -> CodeRelayAnswer { .refused }
  func inviteToGroup(id: String, pairwiseDid: String) async -> CodeRelayAnswer { answer }
}

/// The photo chosen while naming a group becomes its picture once the group exists.
struct CreateGroupPictureTests {
  private let groupRepository = FakeGroupRepository()
  private let controlOutbox = FakeControlOutboxRepository()
  private let socket = FakeWebSocketRepository(connected: true)

  private var useCase: CreateGroupUseCase {
    CreateGroupUseCase(
      groupRepository: groupRepository,
      requireConnection: RequireConnectionUseCase(webSocketRepository: socket),
      setGroupPicture: SetGroupPictureUseCase(
        controlOutbox: controlOutbox,
        flush: FlushControlOutboxUseCase(repository: controlOutbox)))
  }

  private func givenGroupCreates() {
    groupRepository.stub {
      $0.createGroup = { _ in
        .success(
          Conversation(
            id: "group-1", name: "Friends", participants: [], lastMessage: nil, unreadCount: 0,
            isPinned: false, createdAt: 0, updatedAt: 0, type: .group, status: .active,
            avatarUrl: nil))
      }
    }
  }

  @Test("should set the chosen picture as the group picture")
  func setsPicture() async {
    givenGroupCreates()
    let jpeg = Data([1, 2, 3])

    _ = await useCase(groupName: "Friends", picture: jpeg)

    #expect(controlOutbox.calls.contains(.setGroupAvatar(groupId: "group-1", jpeg: jpeg)))
  }

  @Test("should send no picture when none was chosen")
  func noPicture() async {
    givenGroupCreates()

    _ = await useCase(groupName: "Friends")

    #expect(!controlOutbox.calls.contains { if case .setGroupAvatar = $0 { true } else { false } })
  }
}

/// `LeaveGroupUseCase`: nyx-android's `LeaveGroupUseCaseTest`. A blank id never reaches the
/// repository, and the leave succeeds once the repository has recorded it, whether or not every
/// frame went out at once.
struct LeaveGroupUseCaseTests {
  private let groupRepository = FakeGroupRepository()
  private let controlOutbox = FakeControlOutboxRepository()

  private var useCase: LeaveGroupUseCase {
    LeaveGroupUseCase(
      groupRepository: groupRepository,
      flushControlOutbox: FlushControlOutboxUseCase(repository: controlOutbox),
      flushTimeout: .milliseconds(50))
  }

  @Test("should refuse a blank group id")
  func blankGroupId() async {
    let result = await useCase(groupId: "  ")

    #expect(result.failure != nil)
    #expect(groupRepository.calls.isEmpty)
  }

  @Test("should succeed once the leave is recorded, with frames still queued")
  func queuedFrames() async {
    groupRepository.stub { stubs in
      stubs.leaveGroup = { groupId in
        groupId == "group-1"
          ? .success(GroupFanOutResult(sent: 0, queued: 2))
          : .error(.generalError(message: "wrong group"))
      }
    }

    let result = await useCase(groupId: "group-1")

    #expect(result.value != nil)
  }

  @Test("should hand the repository the member the admin named to take over")
  func handsOnTheSuccessor() async {
    groupRepository.stub { stubs in
      stubs.leaveGroup = { _ in .success(GroupFanOutResult(sent: 1, queued: 0)) }
    }

    let result = await useCase(groupId: "group-1", successor: "did:key:zBob")

    #expect(result.value != nil)
    #expect(groupRepository.calls == [.handGroupTo(groupId: "group-1", successor: "did:key:zBob")])
  }

  @Test("should send the deletes still owed before it leaves, and leave when the flush hangs")
  func flushesFirst() async {
    controlOutbox.stub { stubs in
      stubs.flush = {
        try await Task.sleep(for: .seconds(60))
        return ControlFlushSummary(sent: 0, dropped: 0, owed: 0)
      }
    }
    groupRepository.stub { stubs in
      stubs.leaveGroup = { _ in .success(GroupFanOutResult(sent: 1, queued: 0)) }
    }

    let result = await useCase(groupId: "group-1")

    #expect(controlOutbox.calls == [.flushActedIn("group-1")])
    #expect(result.value != nil)
    #expect(groupRepository.calls.count == 1)
  }

  @Test("should fail when the repository refuses the leave")
  func refused() async {
    groupRepository.stub { stubs in
      stubs.leaveGroup = { _ in .error(.generalError(message: "not active")) }
    }

    let result = await useCase(groupId: "group-1")

    #expect(result.failure != nil)
  }
}

@Suite("Asking who takes over", .timeLimit(.minutes(1)))
struct AskSuccessorUseCaseTests {
  @Test(
    "asks as the leave sheet does: the members who can, by the name shown, the first one picked",
    arguments: [
      (true, true, true), (false, true, false), (true, false, false),
    ])
  func asks(isUs: Bool, onMainDevice: Bool, asked: Bool) async throws {
    let repository = FakeGroupRepository()
    let admin = GroupAdmin(
      isUs: isUs, successors: ["did:b", "did:a"], unable: ["did:c"], onMainDevice: onMainDevice)
    let members = [
      GroupMember(name: "Ana", groupDid: "did:a"),
      GroupMember(name: "Bo", groupDid: "did:b", nickname: "Boki"),
      GroupMember(name: "Ceda", groupDid: "did:c"),
    ]
    repository.stub { stubs in
      stubs.observeGroupAdmin = { _ in TestStreams.of(admin) }
      stubs.getGroupMembers = { _ in TestStreams.of(members) }
    }

    let choice = try await AskSuccessorUseCase(groupRepository: repository)("group-1")

    let expected = SuccessorChoice(
      candidates: [
        SuccessorCandidate(groupDid: "did:b", name: "Boki"),
        SuccessorCandidate(groupDid: "did:a", name: "Ana"),
      ], chosen: "did:b", someNotListed: true)
    #expect(choice == (asked ? expected : nil))
  }
}
