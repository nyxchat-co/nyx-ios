import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// A group's admin: how one who leaves hands the group on (`docs/protocols/groups.md`, "Handing the
/// group over").
extension GroupRepositoryImpl {
  /// Looks again for `groupId`'s admin: a member moved to the DID a leave had already named. A
  /// failure costs nothing for good, as the next leave or roster looks again.
  public func settleAdmin(groupId: String) async {
    do {
      let at = clock.currentTimeMillis
      let closed = try await rosterLock.withLock {
        try await transaction { () async throws -> RemovalApplied? in
          try await resolveAdmin(groupId: groupId, at: at, lineAt: at)
        }
      }
      try await finishClosing(groupId: groupId, closed: closed)
    } catch is CancellationError {
      return
    } catch {
      log.error("Looking for the admin of a group failed: \(errorTypeName(error))")
    }
  }

  /// Looks again at every group whose admin is somebody else: a lock or a kill can fall between a
  /// member's move and the look that follows it, and nothing else asks before the next leave or
  /// roster.
  public func settleAdmins() async {
    do {
      for groupId in try await groupMemberStore.getGroupsWithAnotherAdmin() {
        try Task.checkCancellation()
        await settleAdmin(groupId: groupId)
      }
    } catch is CancellationError {
      return
    } catch {
      log.error("Looking for the admins of the groups failed: \(errorTypeName(error))")
    }
  }

  /// Hands `groupId` on from an admin who left to the member their leave named, and on from that one
  /// if they left too, inside the caller's transaction; the caller holds `rosterLock`.
  ///
  /// The walk starts at the admin our own row records and follows the name on each `left` tombstone.
  /// It stops at a member who is here, at a tombstone that names nobody, and at a name that is no
  /// member of this group or one who was removed. It runs after every leave and every roster, so the
  /// order in which the leaves and the roster that names the admin arrive does not matter.
  ///
  /// With a new admin the name and the picture start their revisions again unless that is us, the
  /// chat gets a line, and the removals kept from each admin the walk crossed are applied.
  ///
  /// - Returns: what a kept removal that closed the group left owed, or nil when the group is still
  ///   open.
  func resolveAdmin(groupId: String, at: Int64, lineAt: Int64) async throws -> RemovalApplied? {
    guard let recorded = try await groupMemberStore.getAdminDid(groupId: groupId) else {
      return nil
    }
    let start = try await groupMemberStore.currentDidOf(groupId: groupId, did: recorded)
    var admin = start
    var seen: Set<CodeUnitKey> = [CodeUnitKey(start)]
    // The admins after the recorded one, in the order they held the group
    var crossed: [String] = []
    while let left = try await groupMemberStore.getMember(groupId: groupId, groupDid: admin),
      left.leftReason == GroupMemberLeftReason.left.rawValue, let name = left.adminDid
    {
      let named = try await groupMemberStore.currentDidOf(groupId: groupId, did: name)
      guard
        let heir = try await groupMemberStore.getMember(groupId: groupId, groupDid: named),
        heir.leftReason != GroupMemberLeftReason.removed.rawValue,
        seen.insert(CodeUnitKey(named)).inserted
      else { break }
      admin = named
      crossed.append(named)
    }
    if KotlinText.equals(admin, start) { return nil }

    try await groupMemberStore.repointAdmin(groupId: groupId, from: recorded, to: admin)
    // The others count from their own admin's revisions again. Ours stay where we are that admin:
    // later joiners are told from them
    let ourGroupDid = try await groupMemberStore.getOurGroupDid(groupId: groupId)
    if ourGroupDid.map({ !KotlinText.equals($0, admin) }) ?? true {
      try await conversationStore.resetProfileRevs(conversationId: groupId)
    }
    // One who has left as well is no news: the group then has no admin, which the members sheet says
    let heir = try await groupMemberStore.getMember(groupId: groupId, groupDid: admin)
    if heir?.leftAt == nil {
      // One millisecond on, so it reads after the line of the leave that brought it about
      try await writeMemberLine(
        groupId: groupId, event: .admin, memberDid: admin, byDid: nil, at: lineAt + 1)
    }
    return try await settlePendingRemovals(groupId: groupId, at: at, crossed: crossed)
  }

  /// What follows the commit of a removal that closed the group: the DID's closing advertise, the
  /// leave that is owed, and the end of the DID's marks.
  func finishClosing(groupId: String, closed: RemovalApplied?) async throws {
    guard let closedGroupDid = closed?.closedGroupDid else { return }
    // Nothing receives on the DID we were removed from any more
    mediatorAuthAdvertiser.advertiseLater(closedGroupDid)
    if closed?.leaveOwed == true { _ = try await deliverLeave(groupId: groupId) }
    await endGroupDid(closedGroupDid, memberDids: [])
  }

  /// Drops the session with `memberGroupDid` when they left `groupId` and it was kept for their own
  /// phone to be heard.
  func dropSessionOfOneWhoLeft(groupId: String, memberGroupDid: String) async throws {
    // A removal of ours keeps its session until the group-remove is gone, which is not ours to cut
    // short
    let member = try await groupMemberStore.getMember(groupId: groupId, groupDid: memberGroupDid)
    if member?.leftReason == GroupMemberLeftReason.left.rawValue {
      try await dropSessionOf(groupId: groupId, memberGroupDid: memberGroupDid)
    }
  }
}
