import Foundation
import NyxDomain
import NyxProtocol
import Testing

@testable import NyxPersistence

/// `GroupMapper`, nyx-android's `GroupMapper`, which has no test there: every field of each mapping
/// in both directions, the status read by its raw value, and the group name kept as nil when blank.
@Suite
struct GroupMapperTests {
  // MARK: - GroupInvite (outgoing)

  @Test("toDomainModel maps every field, the invitee's pairwise DID as the contact id")
  func toDomainModel() throws {
    let invite = try GroupMapper.toDomainModel(outgoingRecord(status: "ACCEPTED"))

    #expect(
      invite
        == GroupInvite(
          id: "invite-1", groupId: "group-uuid-1", inviteeContactId: "did:key:zInvitee",
          inviterGroupDid: "did:key:zInviter", nonce: "nonce-1", contactName: "Ana",
          createdAt: 1_700_000_000_001, status: .accepted))
  }

  @Test("toDomainModel reads each status by its name", arguments: GroupInviteStatus.allCases)
  func toDomainModelReadsEachStatus(status: GroupInviteStatus) throws {
    #expect(try GroupMapper.toDomainModel(outgoingRecord(status: status.rawValue)).status == status)
  }

  @Test(
    "toDomainModel throws for a status that is no name, as Kotlin's valueOf does",
    arguments: ["", "pending", "Pending", " PENDING", "UNKNOWN"])
  func toDomainModelThrowsForAnUnknownStatus(status: String) {
    #expect(throws: GroupMapper.UnknownInviteStatusError(status: status)) {
      try GroupMapper.toDomainModel(outgoingRecord(status: status))
    }
  }

  @Test("toEntity maps every field back, the status by its name, with no accepter")
  func toEntity() {
    let invite = GroupInvite(
      id: "invite-1", groupId: "group-uuid-1", inviteeContactId: "did:key:zInvitee",
      inviterGroupDid: "did:key:zInviter", nonce: "nonce-1", contactName: "Ana",
      createdAt: 1_700_000_000_001, status: .cancelled)

    #expect(GroupMapper.toEntity(invite) == outgoingRecord(status: "CANCELLED", accepter: nil))
  }

  @Test("toEntity then toDomainModel gives the invite back")
  func outgoingRoundTrip() throws {
    for status in GroupInviteStatus.allCases {
      let invite = try GroupMapper.toDomainModel(outgoingRecord(status: status.rawValue))
      #expect(try GroupMapper.toDomainModel(GroupMapper.toEntity(invite)) == invite)
    }
  }

  @Test("toDomainModels maps each row in order, and throws at a row with an unknown status")
  func toDomainModels() throws {
    var second = outgoingRecord(status: "EXPIRED")
    second.id = "invite-2"

    #expect(
      try GroupMapper.toDomainModels([outgoingRecord(status: "PENDING"), second]).map(\.id) == [
        "invite-1", "invite-2",
      ])
    #expect(try GroupMapper.toDomainModels([]) == [])
    #expect(throws: GroupMapper.UnknownInviteStatusError(status: "LOST")) {
      try GroupMapper.toDomainModels([second, outgoingRecord(status: "LOST")])
    }
  }

  @Test("UnknownInviteStatusError's description leaves the stored text out")
  func unknownStatusDescription() {
    let error = GroupMapper.UnknownInviteStatusError(status: "did:key:zLeaked")

    #expect(error.description == "UnknownInviteStatusError")
    #expect(String(reflecting: error) == "UnknownInviteStatusError")
  }

  // MARK: - IncomingGroupInvite

  @Test("toIncomingDomainModel maps every field, with no invitee pairwise DID")
  func toIncomingDomainModel() {
    #expect(
      GroupMapper.toIncomingDomainModel(incomingRecord(groupName: "Crew"))
        == IncomingGroupInvite(
          groupId: "group-uuid-1", inviterGroupDid: "did:key:zInviter",
          inviterPairwiseDid: "did:key:zInviterPairwise", inviterName: "Bojan", nonce: "nonce-1",
          receivedAt: 1_700_000_000_001, id: "incoming-1", groupName: "Crew",
          inviteePairwiseDid: nil, adminDid: "did:key:zAdmin"))
  }

  @Test("toIncomingDomainModel reads a NULL group name as empty, and keeps a nil admin")
  func toIncomingDomainModelWithoutOptionals() {
    var record = incomingRecord(groupName: nil)
    record.adminDid = nil

    let invite = GroupMapper.toIncomingDomainModel(record)

    #expect(invite.groupName == "")
    #expect(invite.adminDid == nil)
  }

  @Test("an invite's timer round trips through the row, and a row with half a timer has none")
  func incomingInviteTimer() {
    var invite = incoming(groupName: "Crew")
    invite.timer = ChatTimer(secs: 3_600, rev: 4_294_967_296)

    let record = GroupMapper.toIncomingEntity(invite, id: "incoming-1")

    #expect(record.timerSecs == 3_600)
    #expect(record.timerRev == 4_294_967_296)
    #expect(GroupMapper.toIncomingDomainModel(record).timer == invite.timer)
    #expect(GroupMapper.toIncomingEntity(incoming(groupName: "Crew"), id: "i").timerSecs == nil)
    var half = record
    half.timerRev = nil
    #expect(GroupMapper.toIncomingDomainModel(half).timer == nil)
  }

  @Test("an invite's rk round trips through the row, caps included")
  func incomingInviteBundle() {
    let bundle = PeerBundle(
      ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
      kem: Data(repeating: 3, count: 1184), caps: 0xA5)
    var invite = incoming(groupName: "Crew")
    invite.bundle = bundle

    let record = GroupMapper.toIncomingEntity(invite, id: "incoming-1")

    #expect(GroupMapper.toIncomingDomainModel(record).bundle == bundle)
    #expect(GroupMapper.toIncomingDomainModel(record).bundle?.caps == 0xA5)
  }

  @Test(
    "a stored rk that is no whole bundle gives no bundle",
    arguments: [
      "\(String(repeating: "A", count: 43)).\(String(repeating: "A", count: 43))",
      #"{"ik":"\#(String(repeating: "A", count: 43))","otk":"\#(String(repeating: "A", count: 43))"}"#,
      "not json", "",
    ])
  func incomingInviteWithoutABundle(stored: String) {
    var record = incomingRecord(groupName: "Crew")
    record.rk = stored

    #expect(GroupMapper.toIncomingDomainModel(record).bundle == nil)
  }

  @Test("toIncomingEntity maps every field under the id given, PENDING by default")
  func toIncomingEntity() {
    let invite = IncomingGroupInvite(
      groupId: "group-uuid-1", inviterGroupDid: "did:key:zInviter",
      inviterPairwiseDid: "did:key:zInviterPairwise", inviterName: "Bojan", nonce: "nonce-1",
      receivedAt: 1_700_000_000_001, id: "ignored", groupName: "Crew",
      inviteePairwiseDid: "did:key:zNotStored", adminDid: "did:key:zAdmin")

    #expect(
      GroupMapper.toIncomingEntity(invite, id: "incoming-1")
        == incomingRecord(groupName: "Crew", status: "PENDING"))
    #expect(
      GroupMapper.toIncomingEntity(invite, id: "incoming-1", status: "ACCEPTED").status
        == "ACCEPTED")
  }

  @Test(
    "toIncomingEntity stores a blank group name as NULL, by Kotlin's isBlank",
    arguments: ["", " ", "\t\n", "\u{00A0}", "\u{2003}\u{3000}", "\u{1C}"])
  func toIncomingEntityDropsABlankName(name: String) {
    #expect(
      GroupMapper.toIncomingEntity(incoming(groupName: name), id: "incoming-1").groupName == nil)
  }

  @Test(
    "toIncomingEntity keeps a group name that is not blank as it is, spaces included",
    arguments: [" Crew ", "\u{85}", "x", "\u{200B}"])
  func toIncomingEntityKeepsAName(name: String) {
    #expect(
      GroupMapper.toIncomingEntity(incoming(groupName: name), id: "incoming-1").groupName == name)
  }

  @Test("toIncomingDomainModels maps each row in order")
  func toIncomingDomainModels() {
    var second = incomingRecord(groupName: nil)
    second.id = "incoming-2"

    #expect(
      GroupMapper.toIncomingDomainModels([incomingRecord(groupName: "Crew"), second]).map(\.id) == [
        "incoming-1", "incoming-2",
      ])
    #expect(GroupMapper.toIncomingDomainModels([]) == [])
  }

  // MARK: - GroupMember

  @Test("toMemberDomainModel maps the name and group DID, never an admin")
  func toMemberDomainModel() {
    let record = GroupMemberRecord(
      groupId: "group-uuid-1", groupDid: "did:key:zBob", displayName: "Bobo", isSelf: true,
      addedAt: 1, addedByDid: "did:key:zAdder", leftAt: 2, leftReason: "LEFT",
      adminDid: "did:key:zBob")

    #expect(
      GroupMapper.toMemberDomainModel(record)
        == GroupMember(name: "Bobo", groupDid: "did:key:zBob", isAdmin: false))
  }

  @Test("toMemberEntity maps the member into the group, current, with the values given")
  func toMemberEntity() {
    let member = GroupMember(name: "Bobo", groupDid: "did:key:zBob", isAdmin: true)

    #expect(
      GroupMapper.toMemberEntity(
        member, groupId: "group-uuid-1", isSelf: true, addedAt: 1_000, addedByDid: "did:key:zAdder")
        == GroupMemberRecord(
          groupId: "group-uuid-1", groupDid: "did:key:zBob", displayName: "Bobo", isSelf: true,
          addedAt: 1_000, addedByDid: "did:key:zAdder"))
  }

  @Test("toMemberEntity defaults to another member, added now, by nobody recorded")
  func toMemberEntityDefaults() {
    let before = Int64(Date().timeIntervalSince1970 * 1_000)
    let record = GroupMapper.toMemberEntity(
      GroupMember(name: "Bobo", groupDid: "did:key:zBob"), groupId: "group-uuid-1")
    let after = Int64(Date().timeIntervalSince1970 * 1_000)

    #expect(!record.isSelf)
    #expect(record.addedByDid == nil)
    #expect(record.leftAt == nil)
    #expect(record.leftReason == nil)
    #expect(record.adminDid == nil)
    #expect((before - 1)...(after + 1) ~= record.addedAt)
  }

  @Test("toMemberDomainModels maps each row in order")
  func toMemberDomainModels() {
    let rows = ["did:key:zAna", "did:key:zBob"].map {
      GroupMemberRecord(groupId: "group-uuid-1", groupDid: $0, displayName: "", addedAt: 1)
    }

    #expect(
      GroupMapper.toMemberDomainModels(rows).map(\.groupDid) == ["did:key:zAna", "did:key:zBob"])
    #expect(GroupMapper.toMemberDomainModels([]) == [])
  }

  // MARK: - Support

  private func outgoingRecord(status: String, accepter: String? = "did:key:zAccepter")
    -> GroupInviteRecord
  {
    GroupInviteRecord(
      id: "invite-1", groupId: "group-uuid-1", inviteePairwiseDid: "did:key:zInvitee",
      inviterGroupDid: "did:key:zInviter", nonce: "nonce-1", contactName: "Ana",
      createdAt: 1_700_000_000_001, status: status, accepterGroupDid: accepter)
  }

  private func incomingRecord(groupName: String?, status: String = "REJECTED")
    -> IncomingGroupInviteRecord
  {
    IncomingGroupInviteRecord(
      id: "incoming-1", groupId: "group-uuid-1", inviterGroupDid: "did:key:zInviter",
      inviterPairwiseDid: "did:key:zInviterPairwise", inviterName: "Bojan", groupName: groupName,
      nonce: "nonce-1", receivedAt: 1_700_000_000_001, status: status, adminDid: "did:key:zAdmin")
  }

  private func incoming(groupName: String) -> IncomingGroupInvite {
    IncomingGroupInvite(
      groupId: "group-uuid-1", inviterGroupDid: "did:key:zInviter",
      inviterPairwiseDid: "did:key:zInviterPairwise", inviterName: "Bojan", nonce: "nonce-1",
      receivedAt: 1, groupName: groupName)
  }
}
