import NyxDomain
import NyxFoundation
import os

/// An in-memory `GroupRepository` for tests: every call is recorded in `calls`, and each answers
/// with its stub in `Stubs`, which a test replaces through `stub(_:)`.
///
/// An unstubbed lookup finds nothing, an unstubbed stream ends without an element, and an
/// unstubbed `AppResult` member fails with a `generalError` naming the member.
public final class FakeGroupRepository: GroupRepository {
  private let queued = OSAllocatedUnfairLock(initialState: [[String]]())
  private let delivered = OSAllocatedUnfairLock(initialState: [Int64?]())

  /// The mediator's time of each removal recorded, in call order.
  public var removalsDeliveredAt: [Int64?] { delivered.withLock { $0 } }
  /// One call to the repository, with its arguments.
  public enum Call: Hashable, Sendable {
    case createGroup(groupName: String)
    case getOurGroupDid(groupId: String)
    case getGroupMembers(groupId: String)
    case getGroupSenders(groupId: String)
    case getLeftMemberNames
    case getMemberNicknames
    case observeGroupAdmin(groupId: String)
    case getGroupsWeWereRemovedFrom
    case getGroupMembersSnapshot(groupId: String)
    case getOtherMemberDids(groupId: String)
    case hasPendingInvites(groupId: String, writtenAt: Int64)
    case getMembersJoinedAfter(groupId: String, writtenAt: Int64)
    case findGroupIdByMemberDid(String)
    case sendGroupInvite(groupId: String, contactPairwiseDid: String, contactName: String)
    case getPendingOutgoingInvites(groupId: String)
    case getInviteStanding(groupId: String)
    case validateInviteAccept(nonce: String, groupId: String)
    case markInviteAccepted(
      nonce: String, accepterGroupDid: String, accepterName: String, accepterPairwiseDid: String?)
    case storeIncomingInvite(IncomingGroupInvite)
    case getGroupsWithPendingInviteAnswer
    case resendPendingInviteAnswer(groupId: String)
    case getPendingIncomingInvites
    case incomingInvite(groupId: String, inviterGroupDid: String)
    case acceptIncomingInvite(inviteId: String, ourDisplayName: String)
    case rejectIncomingInvite(inviteId: String)
    case updateGroupMembers(groupId: String, senderGroupDid: String, members: [GroupMember])
    case recordMemberLeft(
      groupId: String, memberGroupDid: String, successorDid: String?, fromLinkedDevice: Bool)
    case recordInviteRefused(groupId: String, senderGroupDid: String)
    case recordMemberRemoved(groupId: String, senderGroupDid: String, removedGroupDid: String)
    case removeMember(groupId: String, memberGroupDid: String)
    case getGroupsWithPendingRemove
    case resendPendingRemove(groupId: String)
    case deleteKeysOfEndedMemberships(endedBefore: Int64)
    case leaveGroup(groupId: String)
    case handGroupTo(groupId: String, successor: String)
    case leaveGroupErasing(groupId: String)
    case getGroupsWithPendingLeave
    case getPendingLeaveDids(groupId: String)
    case resendPendingLeave(groupId: String)
    case broadcastMemberList(groupId: String)
    case getGroupsWithPendingRoster
    case resendPendingRoster(groupId: String)
    case finishLeaves
    case settleAdmins
  }

  /// What each member answers.
  public struct Stubs: Sendable {
    public var createGroup: @Sendable (_ groupName: String) async -> AppResult<Conversation> = {
      _ in notStubbed("createGroup")
    }
    public var getOurGroupDid: @Sendable (_ groupId: String) async throws -> String? = { _ in nil }
    public var getGroupMembers:
      @Sendable (_ groupId: String) -> AsyncThrowingStream<[GroupMember], any Error> = { _ in
        TestStreams.of()
      }
    public var getGroupSenders:
      @Sendable (_ groupId: String) -> AsyncThrowingStream<[GroupMember], any Error> = { _ in
        TestStreams.of()
      }
    public var getLeftMemberNames:
      @Sendable () -> AsyncThrowingStream<[String: [String: String]], any Error> = {
        TestStreams.of()
      }
    public var getMemberNicknames: @Sendable () async throws -> [String: String] = { [:] }
    public var observeGroupAdmin:
      @Sendable (_ groupId: String) -> AsyncThrowingStream<GroupAdmin, any Error> = { _ in
        TestStreams.of()
      }
    public var getGroupsWeWereRemovedFrom:
      @Sendable () -> AsyncThrowingStream<Set<String>, any Error> =
        { TestStreams.of() }
    public var getGroupMembersSnapshot:
      @Sendable (_ groupId: String) async throws -> [GroupMember] =
        { _ in [] }
    public var getOtherMemberDids: @Sendable (_ groupId: String) async throws -> [String] = { _ in
      []
    }
    public var hasPendingInvites:
      @Sendable (_ groupId: String, _ writtenAt: Int64) async throws -> Bool = { _, _ in false }
    public var getMembersJoinedAfter:
      @Sendable (_ groupId: String, _ writtenAt: Int64) async throws -> [String] = { _, _ in [] }
    public var findGroupIdByMemberDid: @Sendable (_ groupDid: String) async throws -> String? = {
      _ in nil
    }
    public var sendGroupInvite:
      @Sendable (_ groupId: String, _ contactPairwiseDid: String, _ contactName: String) async ->
        AppResult<GroupInvite> = { _, _, _ in notStubbed("sendGroupInvite") }
    public var getPendingOutgoingInvites:
      @Sendable (_ groupId: String) async throws -> [GroupInvite] =
        { _ in [] }
    public var getInviteStanding:
      @Sendable (_ groupId: String) async throws -> GroupInviteStanding =
        { _ in GroupInviteStanding() }
    public var validateInviteAccept:
      @Sendable (_ nonce: String, _ groupId: String) async throws -> GroupInvite? = { _, _ in nil }
    public var markInviteAccepted:
      @Sendable (
        _ nonce: String, _ accepterGroupDid: String, _ accepterName: String,
        _ accepterPairwiseDid: String?
      ) async -> AppResult<GroupInviteAcceptOutcome> = { _, _, _, _ in
        notStubbed("markInviteAccepted")
      }
    public var storeIncomingInvite: @Sendable (IncomingGroupInvite) async -> AppResult<Void> = {
      _ in notStubbed("storeIncomingInvite")
    }
    public var getGroupsWithPendingInviteAnswer: @Sendable () async throws -> [String] = { [] }
    public var resendPendingInviteAnswer:
      @Sendable (_ groupId: String) async -> AppResult<GroupFanOutResult> = { _ in
        notStubbed("resendPendingInviteAnswer")
      }
    public var getPendingIncomingInvites:
      @Sendable () -> AsyncThrowingStream<[IncomingGroupInvite], any Error> = { TestStreams.of() }
    public var incomingInvite:
      @Sendable (_ groupId: String, _ inviterGroupDid: String) async throws -> NamedInvite = {
        _, _ in .unknown
      }
    public var acceptIncomingInvite:
      @Sendable (_ inviteId: String, _ ourDisplayName: String) async -> AppResult<String> = {
        _, _ in notStubbed("acceptIncomingInvite")
      }
    public var rejectIncomingInvite: @Sendable (_ inviteId: String) async -> AppResult<Void> = {
      _ in notStubbed("rejectIncomingInvite")
    }
    public var updateGroupMembers:
      @Sendable (_ groupId: String, _ senderGroupDid: String, _ members: [GroupMember]) async ->
        AppResult<Void> = { _, _, _ in notStubbed("updateGroupMembers") }
    public var recordMemberLeft:
      @Sendable (_ groupId: String, _ memberGroupDid: String) async -> AppResult<GroupLeaveOutcome> =
        { _, _ in notStubbed("recordMemberLeft") }
    public var recordInviteRefused:
      @Sendable (_ groupId: String, _ senderGroupDid: String) async -> AppResult<Bool> = {
        _, _ in notStubbed("recordInviteRefused")
      }
    public var recordMemberRemoved:
      @Sendable (_ groupId: String, _ senderGroupDid: String, _ removedGroupDid: String) async ->
        AppResult<GroupRemoveOutcome> = { _, _, _ in notStubbed("recordMemberRemoved") }
    public var removeMember:
      @Sendable (_ groupId: String, _ memberGroupDid: String) async -> AppResult<GroupFanOutResult> =
        { _, _ in notStubbed("removeMember") }
    public var getGroupsWithPendingRemove: @Sendable () async throws -> [String] = { [] }
    public var resendPendingRemove:
      @Sendable (_ groupId: String) async -> AppResult<GroupFanOutResult> = { _ in
        notStubbed("resendPendingRemove")
      }
    public var deleteKeysOfEndedMemberships:
      @Sendable (_ endedBefore: Int64) async -> AppResult<Int> =
        { _ in notStubbed("deleteKeysOfEndedMemberships") }
    public var leaveGroup: @Sendable (_ groupId: String) async -> AppResult<GroupFanOutResult> = {
      _ in notStubbed("leaveGroup")
    }
    public var getGroupsWithPendingLeave: @Sendable () async throws -> [String] = { [] }
    public var getPendingLeaveDids: @Sendable (_ groupId: String) async throws -> [String] = { _ in
      []
    }
    public var resendPendingLeave:
      @Sendable (_ groupId: String) async -> AppResult<GroupFanOutResult> =
        { _ in notStubbed("resendPendingLeave") }
    public var broadcastMemberList:
      @Sendable (_ groupId: String) async -> AppResult<GroupFanOutResult> = { _ in
        notStubbed("broadcastMemberList")
      }
    public var getGroupsWithPendingRoster: @Sendable () async throws -> [String] = { [] }
    public var finishLeaves: @Sendable () async -> Void = {}
    public var settleAdmins: @Sendable () async -> Void = {}
    public var resendPendingRoster:
      @Sendable (_ groupId: String) async -> AppResult<GroupFanOutResult> = { _ in
        notStubbed("resendPendingRoster")
      }

    public init() {}
  }

  private struct State: Sendable {
    var calls: [Call] = []
    var stubs = Stubs()
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// Every call so far, in the order it was made.
  public var calls: [Call] { state.withLock { $0.calls } }

  /// Changes the stubs; calls made from then on answer with the new ones.
  public func stub(_ update: (inout Stubs) -> Void) {
    state.withLockUnchecked { update(&$0.stubs) }
  }

  private func record<Stub>(_ call: Call, _ stub: (Stubs) -> Stub) -> Stub {
    state.withLockUnchecked { state in
      state.calls.append(call)
      return stub(state.stubs)
    }
  }

  public func createGroup(groupName: String) async -> AppResult<Conversation> {
    await record(.createGroup(groupName: groupName), \.createGroup)(groupName)
  }

  public func getOurGroupDid(groupId: String) async throws -> String? {
    try await record(.getOurGroupDid(groupId: groupId), \.getOurGroupDid)(groupId)
  }

  public func getGroupMembers(groupId: String) -> AsyncThrowingStream<[GroupMember], any Error> {
    record(.getGroupMembers(groupId: groupId), \.getGroupMembers)(groupId)
  }

  public func getGroupSenders(groupId: String) -> AsyncThrowingStream<[GroupMember], any Error> {
    record(.getGroupSenders(groupId: groupId), \.getGroupSenders)(groupId)
  }

  public func getLeftMemberNames() -> AsyncThrowingStream<[String: [String: String]], any Error> {
    record(.getLeftMemberNames, \.getLeftMemberNames)()
  }

  public func getMemberNicknames() async throws -> [String: String] {
    try await record(.getMemberNicknames, \.getMemberNicknames)()
  }

  public func observeGroupAdmin(groupId: String) -> AsyncThrowingStream<GroupAdmin, any Error> {
    record(.observeGroupAdmin(groupId: groupId), \.observeGroupAdmin)(groupId)
  }

  public func getGroupsWeWereRemovedFrom() -> AsyncThrowingStream<Set<String>, any Error> {
    record(.getGroupsWeWereRemovedFrom, \.getGroupsWeWereRemovedFrom)()
  }

  public func getGroupMembersSnapshot(groupId: String) async throws -> [GroupMember] {
    try await record(.getGroupMembersSnapshot(groupId: groupId), \.getGroupMembersSnapshot)(groupId)
  }

  public func getOtherMemberDids(groupId: String) async throws -> [String] {
    try await record(.getOtherMemberDids(groupId: groupId), \.getOtherMemberDids)(groupId)
  }

  public func hasPendingInvites(groupId: String, writtenAt: Int64) async throws -> Bool {
    try await record(
      .hasPendingInvites(groupId: groupId, writtenAt: writtenAt), \.hasPendingInvites)(
        groupId, writtenAt)
  }

  public func getMembersJoinedAfter(groupId: String, writtenAt: Int64) async throws -> [String] {
    try await record(
      .getMembersJoinedAfter(groupId: groupId, writtenAt: writtenAt), \.getMembersJoinedAfter)(
        groupId, writtenAt)
  }

  public func findGroupIdByMemberDid(_ groupDid: String) async throws -> String? {
    try await record(.findGroupIdByMemberDid(groupDid), \.findGroupIdByMemberDid)(groupDid)
  }

  public func sendGroupInvite(groupId: String, contactPairwiseDid: String, contactName: String)
    async -> AppResult<GroupInvite>
  {
    await record(
      .sendGroupInvite(
        groupId: groupId, contactPairwiseDid: contactPairwiseDid, contactName: contactName),
      \.sendGroupInvite)(groupId, contactPairwiseDid, contactName)
  }

  public func getPendingOutgoingInvites(groupId: String) async throws -> [GroupInvite] {
    try await record(.getPendingOutgoingInvites(groupId: groupId), \.getPendingOutgoingInvites)(
      groupId)
  }

  public func getInviteStanding(groupId: String) async throws -> GroupInviteStanding {
    try await record(.getInviteStanding(groupId: groupId), \.getInviteStanding)(groupId)
  }

  public func validateInviteAccept(nonce: String, groupId: String) async throws -> GroupInvite? {
    try await record(
      .validateInviteAccept(nonce: nonce, groupId: groupId), \.validateInviteAccept)(nonce, groupId)
  }

  public func markInviteAccepted(
    nonce: String,
    accepterGroupDid: String,
    accepterName: String,
    accepterPairwiseDid: String?,
    receivedAt: Int64?
  ) async -> AppResult<GroupInviteAcceptOutcome> {
    await record(
      .markInviteAccepted(
        nonce: nonce, accepterGroupDid: accepterGroupDid, accepterName: accepterName,
        accepterPairwiseDid: accepterPairwiseDid),
      \.markInviteAccepted)(nonce, accepterGroupDid, accepterName, accepterPairwiseDid)
  }

  public func storeIncomingInvite(_ invite: IncomingGroupInvite) async -> AppResult<Void> {
    await record(.storeIncomingInvite(invite), \.storeIncomingInvite)(invite)
  }

  public func getGroupsWithPendingInviteAnswer() async throws -> [String] {
    try await record(.getGroupsWithPendingInviteAnswer, \.getGroupsWithPendingInviteAnswer)()
  }

  public func resendPendingInviteAnswer(groupId: String) async -> AppResult<GroupFanOutResult> {
    await record(.resendPendingInviteAnswer(groupId: groupId), \.resendPendingInviteAnswer)(groupId)
  }

  public func getPendingIncomingInvites() -> AsyncThrowingStream<[IncomingGroupInvite], any Error> {
    record(.getPendingIncomingInvites, \.getPendingIncomingInvites)()
  }

  public func incomingInvite(groupId: String, inviterGroupDid: String) async throws
    -> NamedInvite
  {
    try await record(
      .incomingInvite(groupId: groupId, inviterGroupDid: inviterGroupDid), \.incomingInvite)(
        groupId, inviterGroupDid)
  }

  public func acceptIncomingInvite(inviteId: String, ourDisplayName: String) async
    -> AppResult<String>
  {
    await record(
      .acceptIncomingInvite(inviteId: inviteId, ourDisplayName: ourDisplayName),
      \.acceptIncomingInvite)(inviteId, ourDisplayName)
  }

  public func rejectIncomingInvite(inviteId: String) async -> AppResult<Void> {
    await record(.rejectIncomingInvite(inviteId: inviteId), \.rejectIncomingInvite)(inviteId)
  }

  public func updateGroupMembers(
    groupId: String, senderGroupDid: String, members: [GroupMember], receivedAt: Int64?, own: Bool
  ) async -> AppResult<Void> {
    await record(
      .updateGroupMembers(groupId: groupId, senderGroupDid: senderGroupDid, members: members),
      \.updateGroupMembers)(groupId, senderGroupDid, members)
  }

  public func recordMemberLeft(
    groupId: String, memberGroupDid: String, receivedAt: Int64?, successorDid: String?,
    fromLinkedDevice: Bool
  ) async -> AppResult<GroupLeaveOutcome> {
    await record(
      .recordMemberLeft(
        groupId: groupId, memberGroupDid: memberGroupDid, successorDid: successorDid,
        fromLinkedDevice: fromLinkedDevice), \.recordMemberLeft)(groupId, memberGroupDid)
  }

  public func recordInviteRefused(groupId: String, senderGroupDid: String) async
    -> AppResult<Bool>
  {
    await record(
      .recordInviteRefused(groupId: groupId, senderGroupDid: senderGroupDid),
      \.recordInviteRefused)(groupId, senderGroupDid)
  }

  public func recordMemberRemoved(
    groupId: String, senderGroupDid: String, removedGroupDid: String, receivedAt: Int64?,
    left: Bool, deliveredAt: Int64?
  ) async -> AppResult<GroupRemoveOutcome> {
    delivered.withLock { $0.append(deliveredAt) }
    return await record(
      .recordMemberRemoved(
        groupId: groupId, senderGroupDid: senderGroupDid, removedGroupDid: removedGroupDid),
      \.recordMemberRemoved)(groupId, senderGroupDid, removedGroupDid)
  }

  public func removeMember(groupId: String, memberGroupDid: String, heard: HeardAction?) async
    -> AppResult<GroupFanOutResult>
  {
    await record(.removeMember(groupId: groupId, memberGroupDid: memberGroupDid), \.removeMember)(
      groupId, memberGroupDid)
  }

  public func getGroupsWithPendingRemove() async throws -> [String] {
    try await record(.getGroupsWithPendingRemove, \.getGroupsWithPendingRemove)()
  }

  public func resendPendingRemove(groupId: String) async -> AppResult<GroupFanOutResult> {
    await record(.resendPendingRemove(groupId: groupId), \.resendPendingRemove)(groupId)
  }

  public func deleteKeysOfEndedMemberships(endedBefore: Int64) async -> AppResult<Int> {
    await record(
      .deleteKeysOfEndedMemberships(endedBefore: endedBefore), \.deleteKeysOfEndedMemberships)(
        endedBefore)
  }

  public func leaveGroup(groupId: String, eraseMine: Bool, heard: HeardAction?, successor: String?)
    async -> AppResult<GroupFanOutResult>
  {
    let call: Call =
      if let successor {
        .handGroupTo(groupId: groupId, successor: successor)
      } else {
        eraseMine ? .leaveGroupErasing(groupId: groupId) : .leaveGroup(groupId: groupId)
      }
    return await record(call, \.leaveGroup)(groupId)
  }

  public func getGroupsWithPendingLeave() async throws -> [String] {
    try await record(.getGroupsWithPendingLeave, \.getGroupsWithPendingLeave)()
  }

  public func getPendingLeaveDids(groupId: String) async throws -> [String] {
    try await record(.getPendingLeaveDids(groupId: groupId), \.getPendingLeaveDids)(groupId)
  }

  public func resendPendingLeave(groupId: String) async -> AppResult<GroupFanOutResult> {
    await record(.resendPendingLeave(groupId: groupId), \.resendPendingLeave)(groupId)
  }

  public func broadcastMemberList(groupId: String) async -> AppResult<GroupFanOutResult> {
    await record(.broadcastMemberList(groupId: groupId), \.broadcastMemberList)(groupId)
  }

  public func getGroupsWithPendingRoster() async throws -> [String] {
    try await record(.getGroupsWithPendingRoster, \.getGroupsWithPendingRoster)()
  }

  public func finishLeaves(from ourDid: String?) async {
    await record(.finishLeaves, \.finishLeaves)()
  }

  public func settleAdmins() async {
    await record(.settleAdmins, \.settleAdmins)()
  }

  public func resendPendingRoster(groupId: String) async -> AppResult<GroupFanOutResult> {
    await record(.resendPendingRoster(groupId: groupId), \.resendPendingRoster)(groupId)
  }
}

/// The replays for one mailbox, recorded and answered like those for every DID.
extension FakeGroupRepository {
  public func resendPendingRoster(groupId: String, from ourDid: String?) async
    -> AppResult<GroupFanOutResult>
  {
    await resendPendingRoster(groupId: groupId)
  }

  public func resendPendingInviteAnswer(groupId: String, from ourDid: String?) async
    -> AppResult<GroupFanOutResult>
  {
    await resendPendingInviteAnswer(groupId: groupId)
  }

  public func resendPendingRemove(groupId: String, from ourDid: String?) async
    -> AppResult<GroupFanOutResult>
  {
    await resendPendingRemove(groupId: groupId)
  }

  public func resendPendingLeave(groupId: String, from ourDid: String?) async
    -> AppResult<GroupFanOutResult>
  {
    await resendPendingLeave(groupId: groupId)
  }

  /// The contacts of each round of invites stored ahead of its sends, with how many invites had
  /// been sent by then. Not a `Call`: a test of the sends lists those alone.
  public var queuedRounds: [[String]] { queued.withLock { $0 } }

  public func queueGroupInvites(
    groupId: String, invites: [(contactPairwiseDid: String, contactName: String)]
  ) async {
    let sentBefore = calls.filter { if case .sendGroupInvite = $0 { true } else { false } }.count
    queued.withLock { $0.append(invites.map(\.contactPairwiseDid) + ["after \(sentBefore)"]) }
  }

  public func sendQueuedInvites(from ourDid: String?) async {}
}

/// The failure an unstubbed `AppResult` member answers with.
private func notStubbed<Value>(_ member: String) -> AppResult<Value> {
  .error(AppError.generalError(message: "\(member) is not stubbed"))
}
