import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// `WhistleAttachmentsRepositoryImpl` (`docs/protocols/attachments.md`): the record of what a
/// whistle thread's organisation takes, from its accept, the record as a stream, and whether the
/// source has sent an image in the thread.
///
/// nyx-android's `WhistleAttachmentsRepositoryImplTest`, case for case, over a real SQLCipher
/// database where it runs Room in memory.
@Suite(.timeLimit(.minutes(1)))
final class WhistleAttachmentsRepositoryImplTests: Sendable {
  static let whistleID = "whistle-1"
  static let ourWhistleDID = "did:peer:2.EzOurWhistleDid"
  static let threadDID = "did:peer:2.EzOrganisationThreadDid"

  /// The accept members of docs/protocols/attachments.md.
  static let orgAttachments = JSONObject([
    "send": .array(JSONArray(["image"])),
    "receive": .array(JSONArray(["image", "voice", "file"])),
    "max_bytes": .integer(104_857_600),
  ])

  /// What `orgAttachments` says.
  static let orgSupport = PeerAttachmentSupport.supported(
    receive: [.image, .voice, .file], maxBytes: 104_857_600)

  let db: TestDatabase
  let repository: WhistleAttachmentsRepositoryImpl

  init() async throws {
    db = try TestDatabase()
    repository = Self.repository(db)
    try await db.insert(Self.whistle(Self.whistleID))
  }

  private static func repository(_ db: TestDatabase) -> WhistleAttachmentsRepositoryImpl {
    WhistleAttachmentsRepositoryImpl(
      whistleFeaturesStore: WhistleFeaturesStore(database: db.database),
      attachmentStore: AttachmentStore(database: db.database),
      conversationStore: db.conversations)
  }

  private var whistleFeatures: WhistleFeaturesStore { WhistleFeaturesStore(database: db.database) }
  private var attachments: AttachmentStore { AttachmentStore(database: db.database) }

  // MARK: - the accept

  @Test("should take from the accept the kinds and size its organisation receives")
  func takesAcceptKinds() async throws {
    // When
    try await repository.storeFromAccept(
      conversationId: Self.whistleID, acceptBody: Self.accept(attachments: Self.orgAttachments))

    // Then
    #expect(try await repository.support(conversationId: Self.whistleID) == Self.orgSupport)
  }

  @Test(
    "should record that the organisation takes nothing from an accept with no attachments or with broken members"
  )
  func recordsNothingFromBrokenAccepts() async throws {
    let accepts = [
      Self.accept(),
      Self.accept(features: .array(JSONArray())),
      Self.accept(features: .array(JSONArray(["attachments/1"]))),
      Self.accept(features: .string("attachments/1")),
      Self.accept(
        attachments: JSONObject([
          "send": .array(JSONArray()), "receive": .array(JSONArray(["image"])),
          "max_bytes": .integer(-1),
        ])),
    ]
    for body in accepts {
      // When
      try await repository.storeFromAccept(conversationId: Self.whistleID, acceptBody: body)

      // Then
      #expect(
        try await repository.support(conversationId: Self.whistleID) == .unsupported,
        "\(body.serialized() ?? "")")
    }
  }

  @Test("should read nothing stored as unknown")
  func readsNothingAsUnknown() async throws {
    #expect(try await repository.support(conversationId: Self.whistleID) == .unknown)
  }

  // MARK: - as a stream, and its lifetime

  @Test("should emit the record as it changes")
  func emitsAsItChanges() async throws {
    // Given - a reader that has seen the thread with nothing stored
    var seen = repository.observeSupport(conversationId: Self.whistleID).makeAsyncIterator()
    #expect(try await seen.next() == .unknown)

    // When
    try await repository.storeFromAccept(
      conversationId: Self.whistleID, acceptBody: Self.accept(attachments: Self.orgAttachments))

    // Then
    #expect(try await seen.next() == Self.orgSupport)
    let first = try await NyxTestSupport.first(
      repository.observeSupport(conversationId: Self.whistleID))
    #expect(first == Self.orgSupport)
  }

  @Test("should go with its conversation")
  func goesWithConversation() async throws {
    // Given
    try await repository.storeFromAccept(
      conversationId: Self.whistleID, acceptBody: Self.accept(attachments: Self.orgAttachments))

    // When
    try await db.conversations.deleteConversationById(Self.whistleID)

    // Then
    #expect(try await whistleFeatures.get(conversationId: Self.whistleID) == nil)
  }

  // MARK: - the source's first image

  @Test("should tell whether the source has sent an image in the thread, in any state")
  func tellsSentImage() async throws {
    // Given - the organisation's image, and the source's own file
    try await message("org-message", senderId: Self.threadDID)
    try await attachments.insertAttachments([
      Self.image(testItem("org-item", "org-message", .remote))
    ])
    try await message("source-file", senderId: Self.ourWhistleDID)
    try await attachments.insertAttachments([
      testItem("source-file-item", "source-file", .uploaded)
    ])

    // Then - neither is an image the source sent
    #expect(try await !repository.hasSentImage(conversationId: Self.whistleID))

    // When - the source's first photo, still being prepared
    try await message("source-photo", senderId: Self.ourWhistleDID)
    try await attachments.insertAttachments([
      Self.image(testItem("source-photo-item", "source-photo", .preparing))
    ])

    // Then
    #expect(try await repository.hasSentImage(conversationId: Self.whistleID))
    #expect(try await !repository.hasSentImage(conversationId: "no-such-conversation"))
  }

  // MARK: - fixtures

  private func message(_ id: String, senderId: String) async throws {
    try await db.messages.insertMessage(
      MessageRecord(
        id: id, wireId: id, conversationId: Self.whistleID, senderId: senderId, content: "",
        timestamp: 1_000,
        status: MessageStatus.sent.rawValue, type: MessageType.image.rawValue))
  }

  private static func image(_ item: AttachmentRecord) -> AttachmentRecord {
    var image = item
    image.kind = AttachmentKind.image.rawValue
    return image
  }

  /// An accept with `features`, or with `attachments/1` listed when only `attachments` is given.
  private static func accept(features: JSONValue? = nil, attachments: JSONObject? = nil)
    -> JSONObject
  {
    var body = JSONObject([
      "org_id": .string("org_demo_news"),
      "nonce": .string("nonce"),
      "thread_id": .string("wh_01J"),
      "org_name": .string("Demo News"),
      "auto_reply": .string("Thanks"),
    ])
    if let features {
      body["features"] = features
    } else if attachments != nil {
      body["features"] = .array(JSONArray(["attachments/1"]))
    }
    if let attachments { body["attachments"] = .object(attachments) }
    return body
  }

  private static func whistle(
    _ id: String,
    status: ConversationStatus = .active,
    organisationDid: String = threadDID,
    type: ConversationType = .whistle
  ) -> ConversationRecord {
    conversationRecord(
      id: id, type: type, status: status, name: "Demo News",
      participants: [
        participant(ourWhistleDID, "Me", isCurrentUser: true),
        participant(organisationDid, "Demo News", isCurrentUser: false),
      ])
  }
}
