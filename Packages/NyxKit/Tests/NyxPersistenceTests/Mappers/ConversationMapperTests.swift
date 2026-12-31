import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// nyx-android's `ConversationMapperTest`, one test for each of its tests under its name.
///
/// Two things are worth pinning here. The whistle columns have to round trip, because `org_id` is
/// the only stable handle to an organisation once its DID has been rebound. And an unknown enum
/// value has to degrade rather than throw: this mapper sits on the path every conversation list
/// goes through, so one unreadable row used to empty the user's whole chat list.
///
/// Then the participants column itself: the text Gson writes for it, and how it reads back.
@Suite
struct ConversationMapperTests {
  private static let orgId = "org_demo_news"
  private static let logoUrl = "https://mediator.example.org/orgs/org_demo_news/logo.png"
  private static let whistleDid = "did:peer:2.Ez6LSwhistle"
  private static let openerDid = "did:peer:2.Ez6LSopener"

  private func whistle(
    participants: [Participant] = [
      Participant(
        userId: Self.whistleDid, displayName: "", avatarUrl: nil, role: .member, joinedAt: 0,
        isCurrentUser: true),
      Participant(
        userId: Self.openerDid, displayName: "Demo News", avatarUrl: Self.logoUrl, role: .member,
        joinedAt: 0, isCurrentUser: false),
    ],
    type: ConversationType = .whistle,
    status: ConversationStatus = .pending,
    avatarUrl: String? = Self.logoUrl,
    orgId: String? = Self.orgId
  ) -> Conversation {
    Conversation(
      id: "conversation-1", name: "Demo News", participants: participants, lastMessage: nil,
      unreadCount: 0, isPinned: false, createdAt: 1_700_000_000_000,
      updatedAt: 1_700_000_000_000, type: type, status: status, avatarUrl: avatarUrl,
      orgId: orgId)
  }

  // MARK: - Whistle columns

  @Test("should round trip the organisation id and logo of a whistle")
  func shouldRoundTripTheOrganisationIdAndLogoOfAWhistle() {
    let conversation = whistle()

    let entity = ConversationMapper.toEntity(conversation)
    let restored = ConversationMapper.toDomainModel(entity)

    #expect(entity.orgId == Self.orgId)
    #expect(entity.logoUrl == Self.logoUrl)
    #expect(restored.orgId == Self.orgId)
    #expect(restored.avatarUrl == Self.logoUrl)
    #expect(restored.type == .whistle)
    #expect(restored.status == .pending)
  }

  @Test("should round trip the chat timer and the verification state of a conversation")
  func shouldRoundTripTheControlState() {
    var conversation = whistle(type: .direct, avatarUrl: nil, orgId: nil)
    conversation.disappearSecs = 86_400
    conversation.disappearRev = 9_007_199_254_740_991
    conversation.verifiedVia = "SCAN"
    conversation.verifiedAt = 1_700_000_000_002
    conversation.scanIntake = "QR"
    conversation.scanNonce = "nonce-1"

    let entity = ConversationMapper.toEntity(conversation)
    let restored = ConversationMapper.toDomainModel(entity)

    #expect(entity.disappearSecs == 86_400)
    #expect(entity.disappearRev == 9_007_199_254_740_991)
    #expect(entity.verifiedVia == "SCAN")
    #expect(entity.verifiedAt == 1_700_000_000_002)
    #expect(entity.scanIntake == "QR")
    #expect(entity.scanNonce == "nonce-1")
    #expect(restored.disappearSecs == 86_400)
    #expect(restored.disappearRev == 9_007_199_254_740_991)
    #expect(restored.verifiedVia == "SCAN")
    #expect(restored.verifiedAt == 1_700_000_000_002)
    #expect(restored.scanIntake == "QR")
    #expect(restored.scanNonce == "nonce-1")
  }

  @Test("should read a conversation with no timer and no verification as one without either")
  func shouldDefaultTheControlState() {
    let restored = ConversationMapper.toDomainModel(
      ConversationMapper.toEntity(whistle(type: .direct, avatarUrl: nil, orgId: nil)))

    #expect(restored.disappearSecs == 0)
    #expect(restored.disappearRev == 0)
    #expect(restored.verifiedVia == nil)
    #expect(restored.verifiedAt == nil)
    #expect(restored.scanIntake == nil)
    #expect(restored.scanNonce == nil)
  }

  @Test("should leave the whistle columns null for a direct conversation")
  func shouldLeaveTheWhistleColumnsNullForADirectConversation() {
    let conversation = whistle(type: .direct, status: .active, avatarUrl: nil, orgId: nil)

    let entity = ConversationMapper.toEntity(conversation)

    #expect(entity.orgId == nil)
    #expect(entity.logoUrl == nil)
    #expect(ConversationMapper.toDomainModel(entity).orgId == nil)
  }

  @Test("should round trip a closed whistle")
  func shouldRoundTripAClosedWhistle() {
    // Given a whistle either side has ended
    let conversation = whistle(status: .closed)

    let restored = ConversationMapper.toDomainModel(ConversationMapper.toEntity(conversation))

    #expect(restored.status == .closed)
  }

  @Test("should preserve the participants of a whistle")
  func shouldPreserveTheParticipantsOfAWhistle() throws {
    let restored = ConversationMapper.toDomainModel(ConversationMapper.toEntity(whistle()))

    let ours = restored.participants.filter(\.isCurrentUser)
    let theirs = restored.participants.filter { !$0.isCurrentUser }
    #expect(ours.map(\.userId) == [Self.whistleDid])
    #expect(theirs.map(\.userId) == [Self.openerDid])
  }

  // MARK: - Unreadable enum values

  @Test("should fall back to DIRECT for a conversation type this build does not know")
  func shouldFallBackToDirectForAConversationTypeThisBuildDoesNotKnow() {
    // Given a row written by a newer build
    var entity = ConversationMapper.toEntity(whistle())
    entity.type = "BROADCAST"

    let restored = ConversationMapper.toDomainModel(entity)

    // Then one strange row degrades instead of taking the whole list down with it
    #expect(restored.type == .direct)
  }

  @Test("should fall back to ACTIVE for a conversation status this build does not know")
  func shouldFallBackToActiveForAConversationStatusThisBuildDoesNotKnow() {
    var entity = ConversationMapper.toEntity(whistle())
    entity.status = "ARCHIVED"

    let restored = ConversationMapper.toDomainModel(entity)

    // Then ACTIVE, so an unreadable status never silently hides a conversation or disables
    // sending in it
    #expect(restored.status == .active)
  }

  @Test("should fall back for an empty enum column")
  func shouldFallBackForAnEmptyEnumColumn() {
    var entity = ConversationMapper.toEntity(whistle())
    entity.type = ""
    entity.status = ""

    let restored = ConversationMapper.toDomainModel(entity)

    #expect(restored.type == .direct)
    #expect(restored.status == .active)
  }

  // MARK: - Participant matching

  @Test("should confirm a participant by exact DID rather than a substring of the blob")
  func shouldConfirmAParticipantByExactDidRatherThanASubstringOfTheBlob() {
    // Given a peer whose display name happens to contain somebody else's DID
    let entity = ConversationMapper.toEntity(
      whistle(participants: [
        Participant(
          userId: Self.whistleDid, displayName: "", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: true),
        Participant(
          userId: Self.openerDid, displayName: "did:peer:2.Ez6LSthread", avatarUrl: nil,
          role: .member, joinedAt: 0, isCurrentUser: false),
      ]))

    // When / Then the name mentions it, but nobody is actually that participant
    #expect(!ConversationMapper.hasParticipant(entity, "did:peer:2.Ez6LSthread"))
    #expect(ConversationMapper.hasParticipant(entity, Self.openerDid))
    #expect(ConversationMapper.firstWithParticipant([entity], "did:peer:2.Ez6LSthread") == nil)
  }

  @Test("should serialize participants to the same blob the entity carries")
  func shouldSerializeParticipantsToTheSameBlobTheEntityCarries() {
    // Given the rebind path, which rewrites only this column
    let conversation = whistle()

    let serialized = ConversationMapper.serializeParticipants(conversation.participants)

    #expect(serialized == ConversationMapper.toEntity(conversation).participants)
  }

  // MARK: - Beyond ConversationMapperTest: the row

  @Test("the row's timestamp is both dates, and is written from updatedAt")
  func timestampIsBothDates() {
    var conversation = whistle()
    conversation.createdAt = 1
    conversation.updatedAt = 2
    conversation.unreadCount = 3
    conversation.isPinned = true
    conversation.mutedUntil = .max

    let entity = ConversationMapper.toEntity(conversation)
    let restored = ConversationMapper.toDomainModel(entity)

    #expect(entity.timestamp == 2)
    #expect((restored.createdAt, restored.updatedAt) == (2, 2))
    #expect(entity.type == "WHISTLE")
    #expect(entity.status == "PENDING")
    #expect((entity.unreadCount, entity.isPinned, entity.mutedUntil) == (3, true, .max))
    #expect(restored.name == "Demo News")
    #expect(restored.lastMessage == nil)
  }

  @Test("toDomainModels pairs each row with the last message under its id; toEntities maps each")
  func listMapping() {
    let rows = ConversationMapper.toEntities([
      whistle(),
      Conversation(
        id: "conversation-2", name: nil, participants: [], lastMessage: nil, unreadCount: 0,
        isPinned: false, createdAt: 5, updatedAt: 5, type: .group,
        status: .active, avatarUrl: nil),
    ])
    let last = Message(
      id: "message-1", conversationId: "conversation-2", senderId: "did:key:zAna",
      content: "hi", timestamp: 5, status: .delivered, type: .text)

    let conversations = ConversationMapper.toDomainModels(
      rows, lastMessages: ["conversation-2": last])

    #expect(rows.map(\.id) == ["conversation-1", "conversation-2"])
    #expect(rows.last?.participants == "[]")
    #expect(conversations.map(\.id) == ["conversation-1", "conversation-2"])
    #expect(conversations.map(\.lastMessage) == [nil, last])
    #expect(ConversationMapper.toDomainModels(rows).allSatisfy { $0.lastMessage == nil })
  }

  @Test("toDomainModels matches a row's id to a key code unit for code unit, as a Kotlin Map does")
  func listMappingMatchesCodeUnits() {
    // KELVIN SIGN and "K" are canonically equivalent, so Swift's String == calls them equal, but
    // their code units differ, so Kotlin's String.equals does not
    let kelvin = "\u{212A}"
    #expect(kelvin == "K")
    let rows = ["K", kelvin].map { id in
      ConversationMapper.toEntity(
        Conversation(
          id: id, name: nil, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
          createdAt: 5, updatedAt: 5, type: .direct, status: .active,
          avatarUrl: nil))
    }
    let last = Message(
      id: "message-1", conversationId: kelvin, senderId: "did:key:zAna", content: "hi",
      timestamp: 5, status: .delivered, type: .text)

    let conversations = ConversationMapper.toDomainModels(rows, lastMessages: [kelvin: last])

    #expect(conversations.map { Array($0.id.utf8) } == [Array("K".utf8), Array(kelvin.utf8)])
    #expect(conversations.map(\.lastMessage) == [nil, last])
  }

  @Test("a fallback warns with a fixed text, never the value it could not read")
  func fallbackWarnsWithoutTheValue() {
    let sink = RecordingLogSink()
    var entity = ConversationMapper.toEntity(whistle())
    entity.type = "did:key:zSecret"
    entity.status = "did:key:zSecret"

    _ = ConversationMapper.toDomainModel(entity, lastMessage: nil, log: sink.log(.persistence))
    _ = ConversationMapper.toDomainModel(
      ConversationMapper.toEntity(whistle()), lastMessage: nil, log: sink.log(.persistence))

    #expect(
      sink.messages(at: .warning) == [
        "Unknown conversation type in the database, defaulting to DIRECT",
        "Unknown conversation status in the database, defaulting to ACTIVE",
      ])
    #expect(sink.messages.allSatisfy { !$0.contains("zSecret") })
  }

  @Test("the enum names compare code unit for code unit, as Java's valueOf does")
  func enumNamesCompareCodeUnits() {
    var entity = ConversationMapper.toEntity(whistle())
    // "GROUP" with a combining acute after the O: no constant has that name
    entity.type = "GRO\u{301}UP"
    entity.status = "active"

    let restored = ConversationMapper.toDomainModel(entity)

    #expect(restored.type == .direct)
    #expect(restored.status == .active)
  }

  // MARK: - Beyond ConversationMapperTest: the participants column

  /// `\u` and `hex`: one of Gson's escapes, as it appears in the text.
  private func escape(_ hex: String) -> String {
    "\\" + "u" + hex
  }

  @Test("serializeParticipants writes Gson's text: field order, no whitespace, avatarUrl omitted")
  func serializeWritesGsonText() {
    let text = ConversationMapper.serializeParticipants(whistle().participants)

    #expect(
      text
        == #"[{"userId":"did:peer:2.Ez6LSwhistle","displayName":"","role":"MEMBER","joinedAt":0,"#
        + #""isCurrentUser":true},{"userId":"did:peer:2.Ez6LSopener","displayName":"Demo News","#
        + #""avatarUrl":"https://mediator.example.org/orgs/org_demo_news/logo.png","role":"MEMBER","#
        + #""joinedAt":0,"isCurrentUser":false}]"#)
    #expect(ConversationMapper.serializeParticipants([]) == "[]")
  }

  @Test("serializeParticipants escapes strings as Gson's HTML-safe writer does")
  func serializeEscapesAsGson() {
    let name =
      "a\"b\\c<>&='/" + "\u{2028}\u{2029}\u{1}\u{1F}\t\u{8}\n\r\u{C}\u{7F}\u{E9}\u{1F600}"
    let participant = Participant(
      userId: "did:key:z1", displayName: name, avatarUrl: nil, role: .admin,
      joinedAt: -9_223_372_036_854_775_808, isCurrentUser: false)

    let text = ConversationMapper.serializeParticipants([participant])

    let expectedName =
      #""a\"b\\c"# + escape("003c") + escape("003e") + escape("0026") + escape("003d")
      + escape("0027") + "/" + escape("2028") + escape("2029") + escape("0001") + escape("001f")
      + #"\t\b\n\r\f"# + "\u{7F}\u{E9}\u{1F600}\""
    #expect(
      text
        == #"[{"userId":"did:key:z1","displayName":"# + expectedName
        + #","role":"ADMIN","joinedAt":-9223372036854775808,"isCurrentUser":false}]"#)
    #expect(ConversationMapper.toDomainModel(row(text)).participants == [participant])
  }

  @Test("the DID a contact had before its last move is kept in the text Android writes")
  func keepsTheFormerDid() {
    let moved = Participant(
      userId: "did:peer:2.EzNow", displayName: "Peer", avatarUrl: nil, role: .member, joinedAt: 5,
      isCurrentUser: false, formerDid: "did:peer:2.EzFormer", formerUntil: 7_000)

    let text = ConversationMapper.serializeParticipants([moved])

    #expect(
      text.hasSuffix(
        #""isCurrentUser":false,"formerDid":"did:peer:2.EzFormer","formerUntil":7000}]"#))
    #expect(ConversationMapper.toDomainModel(row(text)).participants == [moved])
  }

  private func row(_ participants: String) -> ConversationRecord {
    ConversationRecord(
      id: "conversation-1", displayName: nil, participants: participants, timestamp: 0,
      type: "DIRECT")
  }

  private func participants(_ json: String) -> [Participant] {
    ConversationMapper.toDomainModel(row(json)).participants
  }

  @Test("Android's own rows read back, with the members in any order and avatarUrl left out")
  func readsAndroidRows() {
    let read = participants(
      #"[{"userId":"user1","displayName":"User 1","role":"OWNER","isCurrentUser":true,"#
        + #""joinedAt":1000},{"isCurrentUser":false,"joinedAt":2,"role":"MEMBER","#
        + #""avatarUrl":"https://example.org/a.png","displayName":"Peer","userId":"peer"}]"#)

    #expect(
      read == [
        Participant(
          userId: "user1", displayName: "User 1", avatarUrl: nil, role: .owner, joinedAt: 1000,
          isCurrentUser: true),
        Participant(
          userId: "peer", displayName: "Peer", avatarUrl: "https://example.org/a.png",
          role: .member, joinedAt: 2, isCurrentUser: false),
      ])
  }

  @Test("the rows an Android release build wrote under the letters R8 gave the fields read back")
  func readsShortenedAndroidRows() {
    // As 1.0.2 wrote them, then as a build that had kept the avatar does
    let dropped = participants(
      #"[{"a":"us","b":"","c":"OWNER","d":7,"e":true},"#
        + #"{"a":"peer","b":"Ana","c":"MEMBER","d":8,"e":false}]"#)
    let kept = participants(
      #"[{"a":"us","b":"","d":"OWNER","e":7,"f":true},"#
        + #"{"a":"peer","b":"Ana","c":"https://example.org/a.png","d":"MEMBER","e":8,"f":false}]"#)

    let us = Participant(
      userId: "us", displayName: "", avatarUrl: nil, role: .owner, joinedAt: 7, isCurrentUser: true)
    func ana(_ avatarUrl: String?) -> Participant {
      Participant(
        userId: "peer", displayName: "Ana", avatarUrl: avatarUrl, role: .member, joinedAt: 8,
        isCurrentUser: false)
    }
    #expect(dropped == [us, ana(nil)])
    #expect(kept == [us, ana("https://example.org/a.png")])
  }

  @Test("a missing or null joinedAt, isCurrentUser or avatarUrl reads as Gson's default")
  func missingOptionalFieldsDefault() {
    let read = participants(
      #"[{"userId":"u","displayName":"n","role":"ADMIN"},"#
        + #"{"userId":"v","displayName":"m","role":"MEMBER","avatarUrl":null,"joinedAt":null,"#
        + #""isCurrentUser":null,"extra":{"nested":[1,2]}}]"#)

    #expect(
      read == [
        Participant(
          userId: "u", displayName: "n", avatarUrl: nil, role: .admin, joinedAt: 0,
          isCurrentUser: false),
        Participant(
          userId: "v", displayName: "m", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: false),
      ])
  }

  @Test("a fraction-free joinedAt written as a decimal reads as its integer")
  func integralDecimalJoinedAt() {
    let read = participants(
      #"[{"userId":"u","displayName":"n","role":"ADMIN","joinedAt":1000.0},"#
        + #"{"userId":"v","displayName":"n","role":"ADMIN","joinedAt":1e3}]"#)

    #expect(read.map(\.joinedAt) == [1000, 1000])
  }

  @Test(
    "a column that does not read, or one participant Gson or Kotlin refuses, reads as no one",
    arguments: [
      "",
      "not json",
      "null",
      "{}",
      #"{"userId":"u"}"#,
      #"["u"]"#,
      "[null]",
      #"[{"displayName":"n","role":"ADMIN"}]"#,
      #"[{"userId":null,"displayName":"n","role":"ADMIN"}]"#,
      #"[{"userId":"u","role":"ADMIN"}]"#,
      #"[{"userId":"u","displayName":"n"}]"#,
      #"[{"userId":"u","displayName":"n","role":"KING"}]"#,
      #"[{"userId":"u","displayName":"n","role":"admin"}]"#,
      #"[{"userId":"u","displayName":"n","role":"ADMIN","joinedAt":1.5}]"#,
      #"[{"userId":"u","displayName":"n","role":"ADMIN","isCurrentUser":1}]"#,
      #"[{"userId":"u","displayName":"n","role":"ADMIN","avatarUrl":{}}]"#,
      #"[{"userId":"u","displayName":"n","role":"ADMIN"},{"userId":"v"}]"#,
      #"[{"userId":"u","displayName":"n","role":"ADMIN"}"#,
    ])
  func unreadableColumnsReadAsNoOne(_ json: String) {
    #expect(participants(json).isEmpty)
  }

  @Test("participantIds and currentUserIds read the column as hasParticipant does")
  func participantAndCurrentUserIds() {
    let json = ConversationMapper.serializeParticipants(whistle().participants)

    #expect(ConversationMapper.participantIds(json) == [Self.whistleDid, Self.openerDid])
    #expect(ConversationMapper.currentUserIds(json) == [Self.whistleDid])
    #expect(ConversationMapper.participantIds("not json").isEmpty)
    #expect(ConversationMapper.currentUserIds("[]").isEmpty)
  }

  @Test("hasParticipant compares the DID code unit for code unit")
  func hasParticipantComparesCodeUnits() {
    // U+212A KELVIN SIGN is canonically equivalent to "K", so Swift's == takes them for equal
    let entity = row(
      ConversationMapper.serializeParticipants([
        Participant(
          userId: "did:key:z\u{212A}", displayName: "", avatarUrl: nil, role: .member,
          joinedAt: 0, isCurrentUser: false)
      ]))

    #expect(ConversationMapper.hasParticipant(entity, "did:key:z\u{212A}"))
    #expect(!ConversationMapper.hasParticipant(entity, "did:key:zK"))
    #expect(ConversationMapper.firstWithParticipant([entity], "did:key:zK") == nil)
  }
}
