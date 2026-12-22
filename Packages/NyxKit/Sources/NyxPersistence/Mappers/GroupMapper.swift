import NyxDomain
import NyxFoundation
import NyxProtocol

/// Converts between the group records of the database and the domain models: nyx-android's
/// `data/local/database/mapper/GroupMapper.kt`, one function per Kotlin function.
public enum GroupMapper {
  /// An invite row whose `status` is no `GroupInviteStatus`: where Kotlin's
  /// `GroupInviteStatus.valueOf` throws `IllegalArgumentException`.
  ///
  /// Its description leaves the stored text out.
  public struct UnknownInviteStatusError: Error, Equatable, Sendable, CustomStringConvertible,
    CustomDebugStringConvertible
  {
    /// The text the row holds.
    public let status: String

    public init(status: String) {
      self.status = status
    }

    public var description: String { "UnknownInviteStatusError" }

    public var debugDescription: String { description }
  }

  // MARK: - GroupInvite (outgoing)

  /// `entity` as the domain's invite: `inviteePairwiseDid` as `inviteeContactId`, the status by its
  /// raw value. The accepter's group DID is left out.
  ///
  /// - Throws: `UnknownInviteStatusError` for a status that is no `GroupInviteStatus` raw value.
  public static func toDomainModel(_ entity: GroupInviteRecord) throws -> GroupInvite {
    guard let status = GroupInviteStatus(rawValue: entity.status) else {
      throw UnknownInviteStatusError(status: entity.status)
    }
    return GroupInvite(
      id: entity.id,
      groupId: entity.groupId,
      inviteeContactId: entity.inviteePairwiseDid,
      inviterGroupDid: entity.inviterGroupDid,
      nonce: entity.nonce,
      contactName: entity.contactName,
      createdAt: entity.createdAt,
      status: status)
  }

  /// `invite` as a row, with no accepter's group DID.
  public static func toEntity(_ invite: GroupInvite) -> GroupInviteRecord {
    GroupInviteRecord(
      id: invite.id,
      groupId: invite.groupId,
      inviteePairwiseDid: invite.inviteeContactId,
      inviterGroupDid: invite.inviterGroupDid,
      nonce: invite.nonce,
      contactName: invite.contactName,
      createdAt: invite.createdAt,
      status: invite.status.rawValue)
  }

  /// Each of `entities` as `toDomainModel(_:)` maps it, in order.
  ///
  /// - Throws: `UnknownInviteStatusError` at the first row with an unknown status.
  public static func toDomainModels(_ entities: [GroupInviteRecord]) throws -> [GroupInvite] {
    try entities.map(toDomainModel)
  }

  // MARK: - IncomingGroupInvite

  /// `entity` as the domain's incoming invite: a nil group name as empty text, with no
  /// `inviteePairwiseDid`, which is not stored.
  public static func toIncomingDomainModel(_ entity: IncomingGroupInviteRecord)
    -> IncomingGroupInvite
  {
    IncomingGroupInvite(
      groupId: entity.groupId,
      inviterGroupDid: entity.inviterGroupDid,
      inviterPairwiseDid: entity.inviterPairwiseDid,
      inviterName: entity.inviterName,
      nonce: entity.nonce,
      receivedAt: entity.receivedAt,
      id: entity.id,
      groupName: entity.groupName ?? "",
      adminDid: entity.adminDid,
      bundle: entity.rk.flatMap(decodeStoredBundle),
      timer: timerOf(entity))
  }

  /// The timer a row holds: its seconds and revision when both are there, else none.
  private static func timerOf(_ entity: IncomingGroupInviteRecord) -> ChatTimer? {
    guard let secs = entity.timerSecs, let rev = entity.timerRev else { return nil }
    return ChatTimer(secs: secs, rev: rev)
  }

  /// A bundle stored as the JSON text of its `rk` object, or nil when the text is not a whole one.
  private static func decodeStoredBundle(_ stored: String) -> PeerBundle? {
    guard let object = try? JSONObject(parsing: stored) else { return nil }
    return PeerBundle.decode(object)
  }

  /// `invite` as a row under `id` with `status`: a blank group name, by Kotlin's `isBlank`
  /// (`AndroidText.isBlank`), as nil. The invite's `inviteePairwiseDid` and `id` are not stored.
  public static func toIncomingEntity(
    _ invite: IncomingGroupInvite,
    id: String,
    status: String = "PENDING"
  ) -> IncomingGroupInviteRecord {
    IncomingGroupInviteRecord(
      id: id,
      groupId: invite.groupId,
      inviterGroupDid: invite.inviterGroupDid,
      inviterPairwiseDid: invite.inviterPairwiseDid,
      inviterName: invite.inviterName,
      groupName: AndroidText.isBlank(invite.groupName) ? nil : invite.groupName,
      nonce: invite.nonce,
      receivedAt: invite.receivedAt,
      status: status,
      adminDid: invite.adminDid,
      rk: invite.bundle.flatMap { $0.encoded().serialized() },
      timerSecs: invite.timer?.secs,
      timerRev: invite.timer?.rev)
  }

  /// Each of `entities` as `toIncomingDomainModel(_:)` maps it, in order.
  public static func toIncomingDomainModels(_ entities: [IncomingGroupInviteRecord])
    -> [IncomingGroupInvite]
  {
    entities.map(toIncomingDomainModel)
  }

  // MARK: - GroupMember

  /// `entity` as the domain's member: its name and group DID, never an admin, which only a
  /// roster marks.
  public static func toMemberDomainModel(_ entity: GroupMemberRecord) -> GroupMember {
    GroupMember(name: entity.displayName, groupDid: entity.groupDid)
  }

  /// `member` as a row of `groupId`, current, with no creator recorded. `addedAt` defaults to now
  /// on the wall clock, as Kotlin's default reads `System.currentTimeMillis()`.
  public static func toMemberEntity(
    _ member: GroupMember,
    groupId: String,
    isSelf: Bool = false,
    addedAt: Int64 = SystemClock().currentTimeMillis,
    addedByDid: String? = nil
  ) -> GroupMemberRecord {
    GroupMemberRecord(
      groupId: groupId,
      groupDid: member.groupDid,
      displayName: member.name,
      isSelf: isSelf,
      addedAt: addedAt,
      addedByDid: addedByDid)
  }

  /// Each of `entities` as `toMemberDomainModel(_:)` maps it, in order.
  public static func toMemberDomainModels(_ entities: [GroupMemberRecord]) -> [GroupMember] {
    entities.map(toMemberDomainModel)
  }
}
