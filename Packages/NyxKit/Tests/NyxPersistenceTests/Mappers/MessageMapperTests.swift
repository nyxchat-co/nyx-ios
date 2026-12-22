import NyxDomain
import NyxProtocol
import Testing

@testable import NyxPersistence

/// nyx-android's `MessageMapperTest`, one test for each of its tests under its name, then the
/// strict enum reads, which throw where Android's `valueOf` throws.
@Suite
struct MessageMapperTests {
  private func createTestMessageEntity(
    id: String = "msg_test",
    conversationId: String = "conv_test",
    senderId: String = "sender_test",
    content: String = "Test content",
    timestamp: Int64 = 1_234_567_890,
    status: String = "SENT",
    type: String = "TEXT",
    attachmentReferences: String? = nil,
    replyToMessageId: String? = nil,
    replyQuote: String? = nil
  ) -> MessageRecord {
    MessageRecord(
      id: id, wireId: id, conversationId: conversationId, senderId: senderId, content: content,
      timestamp: timestamp, status: status, type: type,
      attachmentReferences: attachmentReferences, replyToMessageId: replyToMessageId,
      replyQuote: replyQuote)
  }

  private func createTestAttachmentSummary(
    id: String, itemIndex: Int, kind: String = "IMAGE", filename: String? = nil
  ) -> AttachmentSummary {
    AttachmentSummary(
      id: id, messageId: "msg_test", itemIndex: itemIndex, kind: kind, mediaType: "image/jpeg",
      sniffedType: "image/jpeg", filename: filename, size: 1_000, width: 640, height: 480,
      durationMs: nil, transferState: "AVAILABLE", transferredBytes: 0, peerFetchState: nil)
  }

  private func createTestAttachment() -> NyxDomain.Attachment {
    NyxDomain.Attachment(
      id: "att_0", index: 0, kind: .image, mediaType: "image/jpeg", sniffedType: "image/jpeg",
      filename: nil, size: 1_000, width: 640, height: 480, durationMs: nil,
      transferState: .available, transferredBytes: 0, peerFetchState: nil,
      // The row's sniffed JPEG is what it claims
      matchesClaim: true)
  }

  private func createTestDomainMessage(
    id: String = "msg_test",
    conversationId: String = "conv_test",
    senderId: String = "sender_test",
    content: String = "Test content",
    timestamp: Int64 = 1_234_567_890,
    status: MessageStatus = .sent,
    type: MessageType = .text,
    attachments: [NyxDomain.Attachment] = [],
    replyTo: ReplyTo? = nil
  ) -> Message {
    Message(
      id: id, conversationId: conversationId, senderId: senderId, content: content,
      timestamp: timestamp, status: status, type: type, attachments: attachments,
      replyTo: replyTo)
  }

  @Test("toDomainModel_convertsEntityToDomainModelCorrectly")
  func toDomainModelConvertsEntityToDomainModelCorrectly() throws {
    let messageEntity = MessageRecord(
      id: "msg_123", wireId: "msg_123", conversationId: "conv_456", senderId: "user_789",
      content: "Hello, World!",
      timestamp: 1_234_567_890, status: "SENT", type: "TEXT", attachmentReferences: nil,
      replyToMessageId: nil)

    let domainMessage = try MessageMapper.toDomainModel(messageEntity)

    #expect(domainMessage.id == "msg_123")
    #expect(domainMessage.conversationId == "conv_456")
    #expect(domainMessage.senderId == "user_789")
    #expect(domainMessage.content == "Hello, World!")
    #expect(domainMessage.timestamp == 1_234_567_890)
    #expect(domainMessage.status == .sent)
    #expect(domainMessage.type == .text)
    #expect(domainMessage.attachments.isEmpty)
    #expect(domainMessage.replyTo == nil)
  }

  @Test("toEntity_convertsDomainModelToEntityCorrectly")
  func toEntityConvertsDomainModelToEntityCorrectly() {
    let domainMessage = Message(
      id: "msg_123", conversationId: "conv_456", senderId: "user_789", content: "Hello, World!",
      timestamp: 1_234_567_890, status: .delivered, type: .text, attachments: [],
      replyTo: ReplyTo(id: "reply_to_msg", senderId: "did:key:zAna", kind: .image, text: "look"))

    let messageEntity = MessageMapper.toEntity(domainMessage)

    #expect(messageEntity.id == "msg_123")
    #expect(messageEntity.conversationId == "conv_456")
    #expect(messageEntity.senderId == "user_789")
    #expect(messageEntity.content == "Hello, World!")
    #expect(messageEntity.timestamp == 1_234_567_890)
    #expect(messageEntity.status == "DELIVERED")
    #expect(messageEntity.type == "TEXT")
    #expect(messageEntity.attachmentReferences == nil)
    #expect(messageEntity.replyToMessageId == "reply_to_msg")
    #expect(
      ReplyToCodec.decode(messageEntity.replyQuote)
        == ReplyTo(id: "reply_to_msg", senderId: "did:key:zAna", kind: .image, text: "look"))
  }

  @Test("aRowWithOnlyTheReplyIdStillReadsAsAReplyWithNothingButTheId")
  func aRowWithOnlyTheReplyIdStillReadsAsAReplyWithNothingButTheId() throws {
    let message = try MessageMapper.toDomainModel(
      createTestMessageEntity(replyToMessageId: "legacy-1"))

    #expect(message.replyTo == ReplyTo(id: "legacy-1", senderId: "", kind: .text))
  }

  @Test("aReplyRoundTripsThroughTheEntityAndAPlainMessageKeepsBothColumnsEmpty")
  func aReplyRoundTripsThroughTheEntityAndAPlainMessageKeepsBothColumnsEmpty() throws {
    let reply = ReplyTo(id: "m-1", senderId: "did:key:zBob", kind: .voice)

    let entity = MessageMapper.toEntity(createTestDomainMessage(replyTo: reply))

    #expect(try MessageMapper.toDomainModel(entity).replyTo == reply)
    let plain = MessageMapper.toEntity(createTestDomainMessage())
    #expect(plain.replyToMessageId == nil)
    #expect(plain.replyQuote == nil)
  }

  @Test("toDomainModel_handlesAllMessageStatuses")
  func toDomainModelHandlesAllMessageStatuses() throws {
    let statuses = ["SENDING", "SENT", "DELIVERED", "READ", "FAILED"]
    for statusString in statuses {
      let messageEntity = createTestMessageEntity(status: statusString)

      let domainMessage = try MessageMapper.toDomainModel(messageEntity)

      #expect(domainMessage.status == MessageStatus(rawValue: statusString))
    }
  }

  @Test("toDomainModel_handlesAllMessageTypes")
  func toDomainModelHandlesAllMessageTypes() throws {
    let types = ["TEXT", "IMAGE", "VIDEO", "AUDIO", "FILE", "LOCATION", "SYSTEM"]
    for typeString in types {
      let messageEntity = createTestMessageEntity(type: typeString)

      let domainMessage = try MessageMapper.toDomainModel(messageEntity)

      #expect(domainMessage.type == MessageType(rawValue: typeString))
    }
  }

  @Test("toDomainModel_takesTheAttachmentsFromTheirRowsInItemOrder")
  func toDomainModelTakesTheAttachmentsFromTheirRowsInItemOrder() throws {
    let entity = createTestMessageEntity()
    let rows = [
      createTestAttachmentSummary(id: "att_1", itemIndex: 1, kind: "FILE", filename: "report.pdf"),
      createTestAttachmentSummary(id: "att_0", itemIndex: 0),
    ]

    let domainMessage = try MessageMapper.toDomainModel(entity, attachments: rows)

    #expect(domainMessage.attachments.map(\.id) == ["att_0", "att_1"])
    #expect(domainMessage.attachments.first?.kind == .image)
    #expect(domainMessage.attachments.last?.kind == .file)
    #expect(domainMessage.attachments.last?.filename == "report.pdf")
  }

  @Test("toDomainModel_ignoresTheUnusedAttachmentReferencesColumn")
  func toDomainModelIgnoresTheUnusedAttachmentReferencesColumn() throws {
    // Given a row carrying the JSON shape the column was declared for
    let attachmentReferencesJson = #"[{"id":"att_1","type":"IMAGE","fileName":"photo.jpg"}]"#
    let messageEntity = createTestMessageEntity(attachmentReferences: attachmentReferencesJson)

    let domainMessage = try MessageMapper.toDomainModel(messageEntity)

    // Then no attachment is made up from it: attachments come from their own rows only
    #expect(domainMessage.attachments.isEmpty)
  }

  @Test("toEntity_writesNoAttachmentReferencesForAMessageWithAttachments")
  func toEntityWritesNoAttachmentReferencesForAMessageWithAttachments() {
    let domainMessage = createTestDomainMessage(attachments: [createTestAttachment()])

    let messageEntity = MessageMapper.toEntity(domainMessage)

    #expect(messageEntity.attachmentReferences == nil)
  }

  @Test("roundTripConversion_keepsTheAttachmentsStoredInTheirRows")
  func roundTripConversionKeepsTheAttachmentsStoredInTheirRows() throws {
    // Given a message with one attachment, and the row that stores that attachment
    let original = createTestDomainMessage(attachments: [createTestAttachment()])
    let row = createTestAttachmentSummary(id: "att_0", itemIndex: 0)

    let converted = try MessageMapper.toDomainModel(
      MessageWithAttachments(message: MessageMapper.toEntity(original), attachments: [row]))

    #expect(converted == original)
  }

  @Test("toDomainModels_convertsMultipleEntitiesCorrectly")
  func toDomainModelsConvertsMultipleEntitiesCorrectly() throws {
    let entities = [
      createTestMessageEntity(id: "msg_1", content: "Message 1"),
      createTestMessageEntity(id: "msg_2", content: "Message 2"),
      createTestMessageEntity(id: "msg_3", content: "Message 3"),
    ]

    let domainMessages = try MessageMapper.toDomainModels(entities)

    #expect(domainMessages.count == 3)
    #expect(domainMessages.map(\.id) == ["msg_1", "msg_2", "msg_3"])
    #expect(domainMessages.map(\.content) == ["Message 1", "Message 2", "Message 3"])
  }

  @Test("toEntities_convertsMultipleDomainModelsCorrectly")
  func toEntitiesConvertsMultipleDomainModelsCorrectly() {
    let domainMessages = [
      createTestDomainMessage(id: "msg_1", content: "Message 1"),
      createTestDomainMessage(id: "msg_2", content: "Message 2"),
      createTestDomainMessage(id: "msg_3", content: "Message 3"),
    ]

    let entities = MessageMapper.toEntities(domainMessages)

    #expect(entities.count == 3)
    #expect(entities.map(\.id) == ["msg_1", "msg_2", "msg_3"])
    #expect(entities.map(\.content) == ["Message 1", "Message 2", "Message 3"])
  }

  @Test("roundTripConversion_maintainsDataIntegrity")
  func roundTripConversionMaintainsDataIntegrity() throws {
    let originalMessage = createTestDomainMessage()

    let entity = MessageMapper.toEntity(originalMessage)
    let convertedMessage = try MessageMapper.toDomainModel(entity)

    #expect(convertedMessage.id == originalMessage.id)
    #expect(convertedMessage.conversationId == originalMessage.conversationId)
    #expect(convertedMessage.senderId == originalMessage.senderId)
    #expect(convertedMessage.content == originalMessage.content)
    #expect(convertedMessage.timestamp == originalMessage.timestamp)
    #expect(convertedMessage.status == originalMessage.status)
    #expect(convertedMessage.type == originalMessage.type)
    #expect(convertedMessage.replyTo == originalMessage.replyTo)
  }

  // MARK: - Beyond MessageMapperTest

  @Test("a status or a type that is not a constant's name throws, naming the column only")
  func unknownNamesThrow() {
    #expect(throws: RecordMappingError.unknownEnumName(column: "messages.status")) {
      try MessageMapper.toDomainModel(createTestMessageEntity(status: "read"))
    }
    #expect(throws: RecordMappingError.unknownEnumName(column: "messages.type")) {
      try MessageMapper.toDomainModel(createTestMessageEntity(type: "STICKER"))
    }
    #expect(throws: RecordMappingError.unknownEnumName(column: "messages.status")) {
      try MessageMapper.toDomainModel(createTestMessageEntity(status: ""))
    }
    #expect(
      RecordMappingError.unknownEnumName(column: "messages.status").description
        == "No enum constant for the column messages.status")
  }

  @Test("the list mappings throw for the first row they refuse")
  func listMappingsThrow() {
    let rows = [
      createTestMessageEntity(id: "msg_1"), createTestMessageEntity(id: "msg_2", status: "LOST"),
    ]

    #expect(throws: RecordMappingError.unknownEnumName(column: "messages.status")) {
      try MessageMapper.toDomainModels(rows)
    }
    #expect(throws: RecordMappingError.unknownEnumName(column: "messages.status")) {
      try MessageMapper.toDomainModelsWithAttachments(
        rows.map { MessageWithAttachments(message: $0, attachments: []) })
    }
  }

  @Test("toDomainModelsWithAttachments maps each row with its own items")
  func toDomainModelsWithAttachments() throws {
    let rows = [
      MessageWithAttachments(
        message: createTestMessageEntity(id: "msg_1"),
        attachments: [createTestAttachmentSummary(id: "att_0", itemIndex: 0)]),
      MessageWithAttachments(message: createTestMessageEntity(id: "msg_2"), attachments: []),
    ]

    let messages = try MessageMapper.toDomainModelsWithAttachments(rows)

    #expect(messages.map(\.id) == ["msg_1", "msg_2"])
    #expect(messages.map { $0.attachments.map(\.id) } == [["att_0"], []])
  }

  @Test("the edit and delete dates, the timer and the view-once state travel through the row")
  func controlStateIsStored() throws {
    var message = createTestDomainMessage()
    message.editedAt = 5
    message.deletedAt = 6
    message.ttlSecs = 3_600
    message.expiresAt = 1_700_000_003_600_000
    message.viewOnce = true
    message.viewedAt = 7

    let entity = MessageMapper.toEntity(message)
    let restored = try MessageMapper.toDomainModel(entity)

    #expect(entity.editedAt == 5)
    #expect(entity.deletedAt == 6)
    #expect(entity.ttlSecs == 3_600)
    #expect(entity.expiresAt == 1_700_000_003_600_000)
    #expect(entity.viewOnce)
    #expect(entity.viewedAt == 7)
    #expect(restored == message)
  }

  @Test("a reminder travels through the row by its wire names, and an unknown repeat is none")
  func reminderIsStored() throws {
    var message = createTestDomainMessage()
    message.reminder = NoteReminder(at: 1_800_000_000_000, repeats: .monthly)

    let entity = MessageMapper.toEntity(message)
    var unknown = entity
    unknown.remindRepeat = "yearly"

    #expect(entity.remindAt == 1_800_000_000_000)
    #expect(entity.remindRepeat == "monthly")
    #expect(try MessageMapper.toDomainModel(entity) == message)
    #expect(try MessageMapper.toDomainModel(unknown).reminder == nil)
  }

  @Test("a message with no control state reads as one that does not disappear, was not edited")
  func plainMessageHasNoControlState() throws {
    let restored = try MessageMapper.toDomainModel(
      MessageMapper.toEntity(createTestDomainMessage()))

    #expect(restored.editedAt == nil)
    #expect(restored.deletedAt == nil)
    #expect(restored.ttlSecs == nil)
    #expect(restored.expiresAt == nil)
    #expect(!restored.viewOnce)
    #expect(restored.viewedAt == nil)
  }

  @Test("a link preview survives the mapper without its thumbnail bytes, and says it has one")
  func linkPreviewRoundTrip() throws {
    let preview = LinkPreview(
      url: "https://example.org/a", title: "Example", pageDescription: "A page",
      thumb: [0xFF, 0xD8, 0xFF, 1])
    let message = Message(
      id: "m1", conversationId: "c", senderId: "s", content: "see https://example.org/a",
      timestamp: 1, status: .sent, type: .text, linkPreview: preview)

    let entity = MessageMapper.toEntity(message)
    let back = try MessageMapper.toDomainModel(entity)

    #expect(entity.linkPreview?.contains("example.org") == true)
    #expect(back.linkPreview?.url == preview.url)
    #expect(back.linkPreview?.title == "Example")
    #expect(back.linkPreview?.pageDescription == "A page")
    #expect(back.linkPreview?.thumb == nil)
    #expect(back.linkPreview?.hasThumb == true)
  }

  @Test("a message without a preview, or with an unreadable one, has none")
  func noLinkPreview() throws {
    #expect(
      MessageMapper.toEntity(
        Message(
          id: "m1", conversationId: "c", senderId: "s", content: "x", timestamp: 1, status: .sent,
          type: .text)
      ).linkPreview == nil)

    var entity = createTestMessageEntity()
    entity.linkPreview = "not json"
    #expect(try MessageMapper.toDomainModel(entity).linkPreview == nil)
  }
}
