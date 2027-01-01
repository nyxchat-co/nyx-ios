import Foundation
import NyxFixtures
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The group bodies: the body-level cases of nyx-android's `IncomingGroupMessageHandlerTest`, under
/// its test names and with its JSON, which the `body_group_*` fixtures hold; and the bodies
/// `GroupRepositoryImpl` sends, as `GroupRepositoryImplDuplicateInviteTest` and
/// `GroupRepositoryImplOwnLeaveTest` read them.
struct GroupBodiesTests {
  static let groupId = "group-uuid-1"
  static let inviterGroupDid = "did:key:zInviterGroup00000000"
  static let accepterGroupDid = "did:key:zAccepterGroup0000000"
  static let accepterPairwiseDid = "did:key:zAccepterPairwise0000"
  static let ourPairwiseDid = "did:key:zOurPairwise000000000"
  static let leaverGroupDid = "did:key:zLeaverGroup000000000"
  static let creatorGroupDid = "did:key:zCreatorGroup00000000"
  static let nonce = "nonce-bb1"

  // MARK: - group-invite

  @Test("should store group name and inviter name when group-invite arrives")
  func readsTheInvite() throws {
    let invite = try #require(
      GroupInviteBody.decode(groupInviteBody(groupName: "Projekat", inviterName: "Alice")))

    #expect(invite.groupId == Self.groupId)
    #expect(invite.groupName == "Projekat")
    #expect(invite.inviterName == "Alice")
    #expect(invite.inviterGroupDid == Self.inviterGroupDid)
    #expect(invite.nonce == Self.nonce)
    #expect(invite.invitee == Self.ourPairwiseDid)
  }

  @Test("should store blank names when group-invite omits them")
  func readsAnInviteWithoutNames() throws {
    // Given a peer that sends only the required fields
    let body: JSONValue = [
      "group_id": .string(Self.groupId), "did": .string(Self.inviterGroupDid),
      "nonce": .string(Self.nonce),
    ]

    let invite = try #require(GroupInviteBody.decode(body))

    #expect(invite.groupName == "")
    #expect(invite.inviterName == "")
    // And an inviter that names nobody as the invitee leaves it nil, never blank
    #expect(invite.invitee == nil)
  }

  @Test("should pass on the creator an invite names, and none when it names none")
  func readsTheCreator() {
    let named = GroupInviteBody.decode(groupInviteBody(adminDid: Self.creatorGroupDid))
    let blank = GroupInviteBody.decode(groupInviteBody(adminDid: ""))
    let none = GroupInviteBody.decode(groupInviteBody())

    #expect(
      [named?.adminDid, blank?.adminDid, none?.adminDid] == [Self.creatorGroupDid, nil, nil])
  }

  @Test("should ignore group-invite missing required fields")
  func refusesAnInviteWithoutRequiredFields() {
    // Given an invite with no nonce: nothing could validate the eventual accept
    let noNonce: JSONValue = [
      "group_id": .string(Self.groupId), "did": .string(Self.inviterGroupDid),
    ]

    #expect(GroupInviteBody.decode(noNonce) == nil)
    for member in ["group_id", "did", "nonce"] {
      let invite = groupInviteBody().objectValue?.with(member, " ")
      #expect(GroupInviteBody.decode(invite.map(JSONValue.object)) == nil, "\(member)")
    }
    #expect(GroupInviteBody.decode(nil) == nil)
    #expect(GroupInviteBody.decode("not an object") == nil)
  }

  // MARK: - group-invite-accept

  @Test("should fall back to the name we invited them by when accept carries no name")
  func readsAnAcceptWithoutName() throws {
    // The fallback is the repository's; the body reads as no name
    let accept = try #require(GroupInviteAcceptBody.decode(groupInviteAcceptBody(accepterName: "")))

    #expect(accept.name == "")
    #expect(accept.invitee == Self.accepterPairwiseDid)
  }

  @Test("should pass no accepter pairwise DID when the accept names none or a blank one")
  func readsAnAcceptWithoutInvitee() throws {
    let none = try #require(
      GroupInviteAcceptBody.decode(groupInviteAcceptBody(accepterName: "Bobo", invitee: nil))
    )
    let blank = try #require(
      GroupInviteAcceptBody.decode(groupInviteAcceptBody(accepterName: "Bobo", invitee: " "))
    )

    #expect(
      none
        == GroupInviteAcceptBody(
          groupId: Self.groupId, nonce: Self.nonce, name: "Bobo", invitee: nil))
    #expect(blank == none)
  }

  @Test("refuses an accept without a group id or a nonce")
  func refusesAnAcceptWithoutRequiredFields() {
    for member in ["group_id", "nonce"] {
      let accept = groupInviteAcceptBody(accepterName: "Bobo").objectValue?.without(member)
      #expect(GroupInviteAcceptBody.decode(accept.map(JSONValue.object)) == nil, "\(member)")
    }
  }

  // MARK: - group-members

  @Test("should update members for the group named in the body")
  func readsTheRoster() throws {
    let body = groupMembersBody(
      groupId: Self.groupId,
      members: [("Alice", Self.inviterGroupDid), ("Bobo", Self.accepterGroupDid)]
    )

    let roster = try #require(GroupMembersBody.decode(body))

    #expect(roster.groupId == Self.groupId)
    #expect(
      roster.members == [
        GroupRosterEntry(name: "Alice", groupDid: Self.inviterGroupDid),
        GroupRosterEntry(name: "Bobo", groupDid: Self.accepterGroupDid),
      ]
    )
  }

  @Test("should keep a member whose name is blank and drop one with no DID")
  func keepsNamelessMembers() throws {
    let body = groupMembersBody(
      groupId: Self.groupId, members: [("", Self.accepterGroupDid), ("Nameless", "")])

    let roster = try #require(GroupMembersBody.decode(body))

    // a nameless member is still routable; a DID-less one is not
    #expect(roster.members == [GroupRosterEntry(name: "", groupDid: Self.accepterGroupDid)])
  }

  @Test("should pass on the roster entry marked as the creator, and only a literal true")
  func readsTheCreatorMark() throws {
    let body = groupMembersBody(
      groupId: Self.groupId,
      members: [
        ("Alice", Self.inviterGroupDid), ("Bobo", Self.accepterGroupDid),
        ("Caty", Self.creatorGroupDid),
      ],
      admin: [Self.creatorGroupDid: true, Self.accepterGroupDid: "true"]
    )

    let roster = try #require(GroupMembersBody.decode(body))

    #expect(roster.members.map(\.isAdmin) == [false, false, true])
  }

  @Test("should ignore group-members without a group id")
  func refusesARosterWithoutGroupId() {
    let body: JSONValue = ["members": [["name": "Alice", "did": .string(Self.inviterGroupDid)]]]

    #expect(GroupMembersBody.decode(body) == nil)
  }

  @Test("should ignore an empty member list")
  func readsAnEmptyRosterAsNoMembers() throws {
    // The handler applies nothing for a roster without a routable entry
    let roster = try #require(
      GroupMembersBody.decode(groupMembersBody(groupId: Self.groupId, members: [])))

    #expect(roster.members.isEmpty)
  }

  @Test("refuses a roster whose members is not an array, and skips entries that are not objects")
  func readsOnlyObjectEntries() throws {
    #expect(
      GroupMembersBody.decode(["group_id": .string(Self.groupId), "members": "Alice"]) == nil)

    let body: JSONValue = [
      "group_id": .string(Self.groupId),
      "members": ["Alice", 7, .null, ["name": "Bobo", "did": .string(Self.accepterGroupDid)]],
    ]
    let roster = try #require(GroupMembersBody.decode(body))

    #expect(roster.members == [GroupRosterEntry(name: "Bobo", groupDid: Self.accepterGroupDid)])
  }

  // MARK: - group-leave and group-remove

  @Test("should record the leave of an authenticated sender for the group named in the body")
  func readsTheLeave() {
    #expect(GroupLeaveBody.decode(groupLeaveBody()) == GroupLeaveBody(groupId: Self.groupId))
  }

  @Test("should read erase from a leave only as the Boolean true")
  func readsTheEraseMember() {
    func leave(_ erase: JSONValue?) -> GroupLeaveBody? {
      var body = JSONObject(["group_id": .string(Self.groupId)])
      body["erase"] = erase
      return GroupLeaveBody.decode(.object(body))
    }

    #expect(leave(.bool(true)) == GroupLeaveBody(groupId: Self.groupId, erase: true))
    #expect(leave(.bool(false)) == GroupLeaveBody(groupId: Self.groupId))
    #expect(leave(.string("true")) == GroupLeaveBody(groupId: Self.groupId))
    #expect(leave(.integer(1)) == GroupLeaveBody(groupId: Self.groupId))
    #expect(leave(nil) == GroupLeaveBody(groupId: Self.groupId))
  }

  @Test("should ignore group-leave without a group id or a sender")
  func refusesALeaveWithoutGroupId() {
    // The sender is the handler's to check
    #expect(GroupLeaveBody.decode(groupLeaveBody(groupId: "")) == nil)
  }

  @Test(
    "should record the removal of an authenticated sender for the group and member named in the body"
  )
  func readsTheRemoval() {
    #expect(
      GroupRemoveBody.decode(groupRemoveBody())
        == GroupRemoveBody(groupId: Self.groupId, did: Self.leaverGroupDid)
    )
  }

  @Test("should ignore group-remove without a group id, a member or a sender")
  func refusesARemovalWithoutGroupIdOrMember() {
    // The sender is the handler's to check
    #expect(GroupRemoveBody.decode(groupRemoveBody(groupId: "")) == nil)
    #expect(GroupRemoveBody.decode(groupRemoveBody(did: "")) == nil)
  }

  // MARK: - What the app sends

  @Test("sends an accept with exactly group_id, nonce, name and invitee")
  func encodesTheAccept() {
    let body = GroupInviteAcceptBody(
      groupId: Self.groupId, nonce: Self.nonce, name: "Bobo", invitee: Self.accepterPairwiseDid
    )
    .encoded()

    #expect(body.keys == ["group_id", "nonce", "name", "invitee"])
    #expect(
      GroupInviteAcceptBody(groupId: Self.groupId, nonce: Self.nonce, name: "Bobo", invitee: nil)
        .encoded().keys
        == ["group_id", "nonce", "name"]
    )
  }

  @Test("sends a leave with the group id alone")
  func encodesTheLeave() {
    #expect(
      GroupLeaveBody(groupId: Self.groupId).encoded()
        == JSONObject(["group_id": .string(Self.groupId)]))
  }

  @Test("sends erase after the group id, and only when asked")
  func encodesTheEraseMember() {
    #expect(
      GroupLeaveBody(groupId: Self.groupId, erase: true).encoded().keys == ["group_id", "erase"])
    #expect(GroupLeaveBody(groupId: Self.groupId, erase: false).encoded().keys == ["group_id"])
  }

  @Test("marks only the creator's roster entry, with admin true")
  func encodesTheCreatorMark() {
    let body = GroupMembersBody(
      groupId: Self.groupId,
      members: [
        GroupRosterEntry(name: "Alice", groupDid: Self.inviterGroupDid),
        GroupRosterEntry(name: "Caty", groupDid: Self.creatorGroupDid, isAdmin: true),
      ]
    ).encoded()

    let entries = (body["members"]?.arrayValue ?? []).compactMap { $0?.objectValue }
    #expect(entries.map(\.keys) == [["name", "did"], ["name", "did", "admin"]])
    #expect(entries.last?["admin"] == true)
  }

  @Test(
    "reads each fixture and writes it back byte for byte",
    arguments: [
      "body_group_invite.json", "body_group_invite_accept.json", "body_group_members.json",
      "body_group_leave.json", "body_group_remove.json",
    ]
  )
  func roundTripsTheFixtures(name: String) throws {
    let text = try fixtureText(name)
    let body = JSONValue.object(try JSONObject.parseStrict(text))

    let written: JSONObject? =
      switch name {
      case "body_group_invite.json": GroupInviteBody.decode(body)?.encoded()
      case "body_group_invite_accept.json": GroupInviteAcceptBody.decode(body)?.encoded()
      case "body_group_members.json": GroupMembersBody.decode(body)?.encoded()
      case "body_group_leave.json": GroupLeaveBody.decode(body)?.encoded()
      default: GroupRemoveBody.decode(body)?.encoded()
      }

    #expect(written?.compactText == text)
  }

  @Test("writes the timer of a group invite last, and the receiver reads it back")
  func encodesTheInviteTimer() throws {
    let invite = GroupInviteBody(
      groupId: Self.groupId, inviterGroupDid: Self.inviterGroupDid, nonce: Self.nonce,
      groupName: "Projekat", inviterName: "Alice", invitee: Self.ourPairwiseDid,
      adminDid: Self.creatorGroupDid, timer: ChatTimer(secs: 86_400, rev: 2))
    let without = GroupInviteBody(
      groupId: Self.groupId, inviterGroupDid: Self.inviterGroupDid, nonce: Self.nonce,
      groupName: "Projekat", inviterName: "Alice", invitee: Self.ourPairwiseDid,
      adminDid: Self.creatorGroupDid)

    let written = invite.encoded()

    #expect(written.keys.last == "timer")
    #expect(written.compactText.hasSuffix(#","timer":{"secs":86400,"rev":2}}"#))
    #expect(
      ChatTimerCodec.ofInvite(written.opt("timer")) == ChatTimer(secs: 86_400, rev: 2))
    #expect(!without.encoded().has("timer"))
  }

  @Test("writes the bodies of the handler test's frames as the fixtures hold them")
  func encodesTheFixtures() throws {
    #expect(
      GroupInviteBody(
        groupId: Self.groupId,
        inviterGroupDid: Self.inviterGroupDid,
        nonce: Self.nonce,
        groupName: "Projekat",
        inviterName: "Alice",
        invitee: Self.ourPairwiseDid,
        adminDid: Self.creatorGroupDid
      ).encoded().compactText == (try fixtureText("body_group_invite.json"))
    )
    #expect(
      GroupInviteAcceptBody(
        groupId: Self.groupId, nonce: Self.nonce, name: "Bobo", invitee: Self.accepterPairwiseDid
      )
      .encoded().compactText == (try fixtureText("body_group_invite_accept.json"))
    )
    #expect(
      GroupMembersBody(
        groupId: Self.groupId,
        members: [
          GroupRosterEntry(name: "Alice", groupDid: Self.inviterGroupDid),
          GroupRosterEntry(name: "Bobo", groupDid: Self.accepterGroupDid),
          GroupRosterEntry(name: "Caty", groupDid: Self.creatorGroupDid, isAdmin: true),
        ]
      ).encoded().compactText == (try fixtureText("body_group_members.json"))
    )
    #expect(
      GroupRemoveBody(groupId: Self.groupId, did: Self.leaverGroupDid).encoded().compactText
        == (try fixtureText("body_group_remove.json"))
    )
  }

  @Test("reads a member that is not a string as optString does")
  func readsMembersAsOptString() throws {
    let body: JSONValue = ["group_id": 7, "did": .null, "nonce": true, "group_name": .double(1.5)]

    let invite = try #require(GroupInviteBody.decode(body))

    #expect(invite.groupId == "7")
    #expect(invite.inviterGroupDid == "null")
    #expect(invite.nonce == "true")
    #expect(invite.groupName == "1.5")
  }

  // MARK: - The handler test's frames, as bodies

  private func groupInviteBody(
    groupName: String = "Projekat", inviterName: String = "Alice", adminDid: String? = nil
  )
    -> JSONValue
  {
    var body = JSONObject([
      "group_id": .string(Self.groupId),
      "did": .string(Self.inviterGroupDid),
      "nonce": .string(Self.nonce),
      "group_name": .string(groupName),
      "inviter_name": .string(inviterName),
      "invitee": .string(Self.ourPairwiseDid),
    ])
    body["admin_did"] = adminDid.map(JSONValue.string)
    return .object(body)
  }

  private func groupInviteAcceptBody(
    accepterName: String, invitee: String? = GroupBodiesTests.accepterPairwiseDid
  ) -> JSONValue {
    var body = JSONObject([
      "group_id": .string(Self.groupId), "nonce": .string(Self.nonce),
      "name": .string(accepterName),
    ])
    body["invitee"] = invitee.map(JSONValue.string)
    return .object(body)
  }

  @Test(
    "a leave that names nobody is the shared vector, and a phone has the shared window to name one")
  func leaveNamingNobody() throws {
    let data = try Fixtures.data("group_handover_fixture.json")
    let fixture = try JSONObject(parsing: String(decoding: data, as: UTF8.self))
    let body = try #require(fixture.optJSONObject("group_leave_plain")?["body"])

    let leave = try #require(GroupLeaveBody.decode(body))

    #expect(leave.admin == nil)
    #expect(
      fixture.optLong("successor_window_ms")
        == AppConstants.Group.keptSessionMaxAge.wholeMilliseconds)
  }

  private func groupLeaveBody(groupId: String = GroupBodiesTests.groupId) -> JSONValue {
    ["group_id": .string(groupId)]
  }

  private func groupRemoveBody(
    groupId: String = GroupBodiesTests.groupId, did: String = GroupBodiesTests.leaverGroupDid
  ) -> JSONValue {
    ["group_id": .string(groupId), "did": .string(did)]
  }

  private func groupMembersBody(
    groupId: String,
    members: [(name: String, did: String)],
    admin: [String: JSONValue] = [:]
  ) -> JSONValue {
    let entries: [JSONValue] = members.map { member in
      var entry = JSONObject(["name": .string(member.name), "did": .string(member.did)])
      entry["admin"] = admin[member.did]
      return .object(entry)
    }
    return ["group_id": .string(groupId), "members": .array(JSONArray(entries))]
  }
}
