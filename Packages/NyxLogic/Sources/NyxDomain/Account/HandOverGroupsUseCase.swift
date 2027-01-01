import NyxFoundation
import os

/// Navia's own word on whether a DID of ours is a mailbox, asked beside the `mailboxes` table: a
/// restore can bring a mailbox back with no row. nil where it cannot tell for this DID; it throws
/// where it can tell for none, as while it is closed.
public typealias MailboxVerdict = @Sendable (_ did: String) async throws -> Bool?

/// A group this account administers with others in it, as an account delete finds it. `successor`
/// is the member who takes it over, the longest standing of those who can, and nil where nobody
/// can: the group is then left with no admin. Its description names nothing of the group.
public struct AdminGroup: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible
{
  public let groupId: String
  public let name: String
  public let successor: String?
  public let successorName: String?
  public let hidden: Bool

  public init(
    groupId: String, name: String, successor: String?, successorName: String?, hidden: Bool
  ) {
    self.groupId = groupId
    self.name = name
    self.successor = successor
    self.successorName = successorName
    self.hidden = hidden
  }

  public var description: String { "AdminGroup" }

  public var debugDescription: String { description }
}

/// The groups that go to a next admin when the account is deleted (`docs/protocols/groups.md`,
/// "At an account delete"): on the main device below Maximum, each group we administer where a
/// member can take over is left naming them, as by hand. Nobody else is told of the delete. A group
/// on a mailbox stays as it is: its frames, just before the account closes, would tie the two. The
/// port of nyx-android's `HandOverGroupsUseCase`.
public struct HandOverGroupsUseCase: Sendable {
  static let resendWait: Duration = .milliseconds(500)

  private let messages: any MessageRepository
  private let groups: any GroupRepository
  private let mailboxes: any MailboxRegistry
  private let mailboxVerdict: MailboxVerdict
  private let isMaximum: @Sendable () -> Bool
  private let isMain: @Sendable () async -> Bool
  private let ownMoveEnds: @Sendable (String) async -> [String]
  private let sleeper: any Clock<Duration>
  /// The groups `callAsFunction` has left, for `anyLeft`: the session can close under a delete,
  /// and a closed database no longer says so.
  private let left = OSAllocatedUnfairLock(initialState: Set<String>())

  /// `ownMoveEnds` are both DIDs of our own move of a group that is under way or was just made,
  /// else none (`GroupMoveLeave`).
  public init(
    messages: any MessageRepository,
    groups: any GroupRepository,
    mailboxes: any MailboxRegistry,
    mailboxVerdict: @escaping MailboxVerdict,
    isMaximum: @escaping @Sendable () -> Bool,
    isMain: @escaping @Sendable () async -> Bool,
    ownMoveEnds: @escaping @Sendable (String) async -> [String]
  ) {
    self.init(
      messages: messages, groups: groups, mailboxes: mailboxes, mailboxVerdict: mailboxVerdict,
      isMaximum: isMaximum, isMain: isMain, ownMoveEnds: ownMoveEnds, sleeper: ContinuousClock())
  }

  init(
    messages: any MessageRepository,
    groups: any GroupRepository,
    mailboxes: any MailboxRegistry,
    mailboxVerdict: @escaping MailboxVerdict,
    isMaximum: @escaping @Sendable () -> Bool,
    isMain: @escaping @Sendable () async -> Bool,
    ownMoveEnds: @escaping @Sendable (String) async -> [String],
    sleeper: any Clock<Duration>
  ) {
    self.messages = messages
    self.groups = groups
    self.mailboxes = mailboxes
    self.mailboxVerdict = mailboxVerdict
    self.isMaximum = isMaximum
    self.isMain = isMain
    self.ownMoveEnds = ownMoveEnds
    self.sleeper = sleeper
  }

  /// Whether a delete of this account hands groups over: on the main device below Maximum.
  public func applies() async -> Bool {
    if isMaximum() { return false }
    return await isMain()
  }

  /// The groups we administer with others in them, hidden ones included; none where a delete hands
  /// nothing over.
  public func plan() async throws -> [AdminGroup] {
    guard await applies() else { return [] }
    var planned: [AdminGroup] = []
    for group in try await conversations() where group.type == .group && group.status == .active {
      let admins = groups.observeGroupAdmin(groupId: group.id)
      guard let admin = try await admins.first(where: { _ in true }), admin.leavesOthers else {
        continue
      }
      var successor = admin.successors.first
      if successor != nil, !(try await maySpeakFromOurs(group.id)) { successor = nil }
      var successorName: String?
      if let successor {
        let members = try await groups.getGroupMembers(groupId: group.id).first { _ in true }
        successorName = members?.first { KotlinText.equals($0.groupDid, successor) }?.shownName
      }
      planned.append(
        AdminGroup(
          groupId: group.id, name: group.name ?? "", successor: successor,
          successorName: successorName, hidden: group.isHidden))
    }
    return planned
  }

  /// Leaves each of `planned` that has a successor, naming them, and returns once every leave frame
  /// that is due now has been handed to the socket, those of an earlier try included: a group that
  /// was left is not planned again. It waits for as long as that takes: the caller bounds it, and
  /// no further group is left once it has cancelled. Each group is looked at again right before a
  /// frame of it goes (`maySpeak`).
  public func callAsFunction(_ planned: [AdminGroup]) async throws {
    guard await applies() else { return }
    for group in planned {
      guard let successor = group.successor, try await maySpeakFromOurs(group.groupId) else {
        continue
      }
      // A leave that has begun is finished whatever becomes of the caller, so a cancel is looked
      // at between two
      try Task.checkCancellation()
      let result = await groups.leaveGroup(groupId: group.groupId, successor: successor)
      if result.value != nil { left.withLock { _ = $0.insert(group.groupId) } }
    }
    var owed = try await groups.getGroupsWithPendingLeave()
    while !owed.isEmpty {
      var still: [String] = []
      for groupId in owed {
        guard try await maySpeakFromLeft(groupId) else { continue }
        try Task.checkCancellation()
        let result = await groups.resendPendingLeave(groupId: groupId)
        // Frames held for later are not waited for
        if result.value.map({ $0.queued > $0.held }) ?? true { still.append(groupId) }
      }
      owed = still
      if !owed.isEmpty { try await sleeper.sleep(for: Self.resendWait) }
    }
  }

  /// Whether any of `planned` has been left: its leave here succeeded, or we are its admin no
  /// more.
  public func anyLeft(_ planned: [AdminGroup]) async -> Bool {
    let gone = left.withLock { $0 }
    if planned.contains(where: { gone.contains($0.groupId) }) { return true }
    for group in planned {
      let admins = groups.observeGroupAdmin(groupId: group.groupId)
      if let admin = try? await admins.first(where: { _ in true }), !admin.isUs { return true }
    }
    return false
  }

  private func conversations() async throws -> [Conversation] {
    try await messages.getConversationsIncludingHidden().first { _ in true } ?? []
  }

  private func maySpeakFromOurs(_ groupId: String) async throws -> Bool {
    await maySpeak(groupId, from: try await groups.getOurGroupDid(groupId: groupId))
  }

  /// Whether every DID the owed leave of `groupId` goes from may still speak.
  private func maySpeakFromLeft(_ groupId: String) async throws -> Bool {
    for did in try await groups.getPendingLeaveDids(groupId: groupId) {
      if await !maySpeak(groupId, from: did) { return false }
    }
    return true
  }

  /// Whether a frame of `groupId` may go from `ourDid` at a delete: not from a mailbox, not while
  /// the group is on its way to or from one, and not from a DID we do not know. The account is
  /// closed right after, which would tie the DIDs to each other.
  private func maySpeak(_ groupId: String, from ourDid: String?) async -> Bool {
    guard let ourDid, let boxes = try? await mailboxes.mailboxDids(),
      !boxes.contains(where: { KotlinText.equals($0, ourDid) }),
      (try? await mailboxVerdict(ourDid)) == false
    else { return false }
    return await ownMoveEnds(groupId).isEmpty
  }
}
