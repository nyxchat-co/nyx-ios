import Foundation
import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// `SendAttachmentsUseCase` (`docs/protocols/attachments.md`, "On the device" step 1): the rows go
/// in through one repository call, the message id goes to the transfer layer after them, and
/// neither depends on the caller staying alive. In a whistle thread the thread's record decides
/// what may go, every refusal names its `AttachmentRefusal`, and a file's picked name stays off the
/// descriptor. nyx-android's `SendAttachmentsUseCaseTest`, with the real permission use case over
/// its fakes in place of a mock of it.
@Suite(.timeLimit(.minutes(1)))
struct SendAttachmentsUseCaseTests {
  private static let conversationId = "conversation-1"
  private static let ourDid = "did:peer:2.Ez6LSour"
  private static let source = "content://com.example.documents/document/42"
  private static let photo =
    "content://media/picker/0/com.android.providers.media.photopicker/media/7"
  private static let cameraVideo =
    "file:///data/user/0/com.nyx.nyxchat/no_backup/tmp/0f8fad5b-d9cb-469f-a165-70867728950e.mp4"
  private static let orgMaxBytes: Int64 = 104_857_600
  private static let now: Int64 = 1_700_000_000_000

  private let messageRepository = FakeMessageRepository()
  private let outgoing = FakeOutgoingAttachmentRepository()
  private let whistles = FakeWhistleAttachmentsRepository()
  private let transfers = FakeAttachmentTransferRepository()
  private let access = FakeNotificationAccessRepository()
  private let prompter = RecordingNotificationPermissionPrompter()
  private let logSink = RecordingLogSink()
  private let useCase: SendAttachmentsUseCase

  init() {
    // The permission is not needed, as Android's mock answers.
    access.requestNeeded = false
    useCase = SendAttachmentsUseCase(
      messageRepository: messageRepository,
      outgoingAttachments: outgoing,
      whistleAttachments: whistles,
      transfers: transfers,
      requestNotificationPermission: RequestNotificationPermissionUseCase(
        accessRepository: access,
        pushAllowed: { true },
        prompter: prompter),
      clock: ManualClock(wall: Date(timeIntervalSince1970: TimeInterval(Self.now) / 1_000)),
      log: logSink.log(.attachments))
    givenConversation(conversation(.direct))
  }

  @Test(
    "should store the message SENDING with its caption and hand its id over after the rows")
  func storesThenHandsOver() async throws {
    // Given
    let timeline = Timeline()
    outgoing.stub { stubs in
      stubs.createMessage = { message, _, _ in
        timeline.record("rows")
        return message
      }
    }
    transfers.stub { $0.enqueueSend = { _ in timeline.record("hand-over") } }

    // When
    let sent = try await useCase(params(caption: "The second page"))

    // Then - one call writes the message and its items, then the transfer layer gets the id
    #expect(timeline.events == ["rows", "hand-over"])
    #expect(
      outgoing.calls == [
        .createMessage(
          sent, items: [OutgoingAttachment(sourceUri: Self.source, kind: .file)], names: .picked)
      ])
    #expect(transfers.calls == [.enqueueSend(messageId: sent.id)])
    #expect(sent.status == .sending)
    #expect(sent.content == "The second page")
    #expect(sent.type == .file)
    #expect(sent.conversationId == Self.conversationId)
    #expect(sent.senderId == Self.ourDid)
    #expect(sent.timestamp == Self.now)
    #expect(MessageId.isValid(sent.id))
  }

  @Test("should store an empty content for no caption")
  func noCaption() async throws {
    // When
    _ = try await useCase(params(caption: nil))

    // Then
    #expect(createdMessages.map(\.content) == [""])
  }

  @Test("should finish the rows and the hand-over when the caller is cancelled in between")
  func cancelledCaller() async throws {
    // Given - the insert is slow, and the chat is closed while it runs
    let release = TestGate()
    outgoing.stub { stubs in
      stubs.createMessage = { message, _, _ in
        try await release.wait()
        return message
      }
    }
    let useCase = useCase
    let params = params(caption: nil)
    let caller = Task { try await useCase(params) }
    #expect(await waitUntil { !outgoing.calls.isEmpty })

    // When
    caller.cancel()
    release.open()
    _ = await caller.result

    // Then - the message went to the transfer layer anyway
    #expect(await waitUntil { !transfers.calls.isEmpty })
    #expect(transfers.calls.count == 1)
  }

  @Test("should ask for the notification permission's first-transfer request")
  func asksForPermission() async throws {
    // When
    _ = try await useCase(params(caption: nil))

    // Then
    #expect(access.calls.contains(.wasPermissionRequested))
  }

  @Test(
    "should store a scheduled message SCHEDULED at its time, hand it over for its preparation, and ask for nothing before it goes"
  )
  func schedulesAndWaits() async throws {
    let at = Self.now + 3_600_000

    let sent = try await useCase(params(caption: "later", scheduledAt: at))

    #expect(createdMessages.map(\.status) == [.scheduled])
    #expect(createdMessages.map(\.scheduledAt) == [at])
    #expect(createdMessages.map(\.timestamp) == [at])
    #expect(transfers.calls == [.enqueueSend(messageId: sent.id)])
    #expect(access.calls.isEmpty)
  }

  @Test("should refuse a time that is not ahead and a chat that takes no scheduled message")
  func refusesASchedule() async throws {
    let ahead = Self.now + 3_600_000
    #expect(
      await validationField(params(scheduledAt: Self.now)) == SendAttachmentsUseCase.fieldTime)
    for chat in [conversation(.whistle), Conversation.noteToSelf(id: Self.conversationId)] {
      givenConversation(chat)
      #expect(
        await validationField(params(scheduledAt: ahead))
          == SendAttachmentsUseCase.fieldConversation)
    }
    expectNothingStored()
  }

  @Test("should still send when the permission request fails")
  func permissionFails() async throws {
    // Given
    access.stub { $0.wasPermissionRequested = { throw TestFailure("no window scene") } }

    // When
    let sent = try await useCase(params(caption: nil))

    // Then
    #expect(sent.status == .sending)
    #expect(transfers.calls == [.enqueueSend(messageId: sent.id)])
    #expect(
      logSink.messages(at: .warning) == ["Notification permission not requested: TestFailure"])
  }

  @Test(
    "should refuse a group of eleven items, no item, a picked voice note, a long caption, a closed or unknown conversation, storing nothing"
  )
  func refusals() async throws {
    let refused: [(SendAttachmentsParams, String)] = [
      (
        params(
          items: (0..<11).map { OutgoingAttachment(sourceUri: "\(Self.source)/\($0)", kind: .file) }
        ), SendAttachmentsUseCase.fieldItems
      ),
      (params(items: []), SendAttachmentsUseCase.fieldItems),
      (
        params(items: [OutgoingAttachment(sourceUri: Self.source, kind: .voice)]),
        SendAttachmentsUseCase.fieldItems
      ),
      (
        params(items: [OutgoingAttachment(sourceUri: Self.source, kind: .video, sentAsFile: true)]),
        SendAttachmentsUseCase.fieldItems
      ),
      (
        params(items: [OutgoingAttachment(sourceUri: Self.photo, kind: .image, sentAsFile: true)]),
        SendAttachmentsUseCase.fieldItems
      ),
      (params(caption: String(repeating: "x", count: 1_001)), SendAttachmentsUseCase.fieldCaption),
    ]
    for (each, field) in refused {
      #expect(await validationField(each) == field)
    }

    givenConversation(conversation(.direct, .closed))
    #expect(await validationField(params()) == SendAttachmentsUseCase.fieldConversation)

    givenConversation(nil)
    #expect(await validationField(params()) == SendAttachmentsUseCase.fieldConversation)

    #expect(createdMessages.isEmpty)
    #expect(transfers.calls.isEmpty)
  }

  // MARK: View once

  @Test("should store a view-once photo or video with the flag, in a direct chat and a group")
  func viewOnceStored() async throws {
    let photo = [OutgoingAttachment(sourceUri: Self.photo, kind: .image)]
    let video = [OutgoingAttachment(sourceUri: Self.cameraVideo, kind: .video)]

    _ = try await useCase(params(items: photo, viewOnce: true))
    givenConversation(conversation(.group))
    _ = try await useCase(params(items: video, viewOnce: true))
    _ = try await useCase(params(items: photo))

    #expect(createdMessages.map(\.viewOnce) == [true, true, false])
    #expect(createdMessages.map(\.type) == [.image, .video, .image])
  }

  @Test(
    "should refuse view once for a caption, several items, a file, a photo sent as a file, a voice note and a whistle, storing nothing"
  )
  func viewOnceRefused() async throws {
    let photo = OutgoingAttachment(sourceUri: Self.photo, kind: .image)
    let refused: [SendAttachmentsParams] = [
      params(caption: "look", items: [photo], viewOnce: true),
      params(items: [photo, photo], viewOnce: true),
      params(viewOnce: true),
      params(
        items: [OutgoingAttachment(sourceUri: Self.photo, kind: .file, sentAsFile: true)],
        viewOnce: true),
      SendAttachmentsParams(
        conversationId: Self.conversationId, senderId: Self.ourDid, caption: nil, items: [],
        voiceNote: voiceNoteDraft(), viewOnce: true),
    ]
    for each in refused {
      #expect(await validationField(each) == SendAttachmentsUseCase.fieldItems)
    }

    givenConversation(conversation(.whistle))
    #expect(
      await validationField(params(items: [photo], viewOnce: true))
        == SendAttachmentsUseCase.fieldItems)

    #expect(createdMessages.isEmpty)
    #expect(transfers.calls.isEmpty)
  }

  @Test("should send a photo, and a photo sent as a file, into a direct conversation")
  func photoIntoDirect() async throws {
    // When
    _ = try await useCase(params(items: [OutgoingAttachment(sourceUri: Self.photo, kind: .image)]))
    _ = try await useCase(
      params(items: [OutgoingAttachment(sourceUri: Self.photo, kind: .file, sentAsFile: true)]))

    // Then
    #expect(createdMessages.map(\.type) == [.image, .file])
    #expect(createdNames == [.picked, .picked])
  }

  @Test("should store a photo as an IMAGE message, with files beside it")
  func photoWithFiles() async throws {
    // Given - the attach sheet decided the kinds before the rows exist
    let items = [
      OutgoingAttachment(sourceUri: "\(Self.source)/photo", kind: .image),
      OutgoingAttachment(sourceUri: Self.source, kind: .file),
    ]

    // When
    let sent = try await useCase(params(items: items))

    // Then - the message's type is the first item's kind
    #expect(outgoing.calls == [.createMessage(sent, items: items, names: .picked)])
    #expect(sent.type == .image)
    #expect(transfers.calls == [.enqueueSend(messageId: sent.id)])
  }

  @Test("should store a picked or recorded video as a VIDEO message, with a photo beside it")
  func videos() async throws {
    // Given - a photo picker video, and one the in-app camera recorded into tmp/
    let items = [
      OutgoingAttachment(sourceUri: "\(Self.source)/video", kind: .video),
      OutgoingAttachment(sourceUri: Self.cameraVideo, kind: .video),
      OutgoingAttachment(sourceUri: Self.photo, kind: .image),
    ]

    // When
    let sent = try await useCase(params(items: items))

    // Then - stored as picked, the preparer transcodes each one
    #expect(outgoing.calls == [.createMessage(sent, items: items, names: .picked)])
    #expect(sent.type == .video)
    #expect(transfers.calls == [.enqueueSend(messageId: sent.id)])
  }

  @Test("should refuse a video in a whistle thread, which takes none")
  func videoIntoWhistle() async throws {
    // Given - what a source's organisation takes at most: images, voice notes and documents
    givenWhistle(.supported(receive: [.image, .voice, .file], maxBytes: Self.orgMaxBytes))

    // Then
    #expect(
      await refusalOf(
        params(items: [OutgoingAttachment(sourceUri: "\(Self.source)/video", kind: .video)]))
        == .kindNotAccepted)
    expectNothingStored()
  }

  @Test("should send into a group")
  func intoGroup() async throws {
    // Given
    givenConversation(conversation(.group))

    // When
    _ = try await useCase(params())

    // Then
    #expect(transfers.calls.count == 1)
  }

  // MARK: Voice notes

  @Test(
    "should store a voice note as one AUDIO message through its own repository call, then hand it over"
  )
  func voiceNote() async throws {
    // Given - a draft the composer holds, already encrypted
    let draft = voiceNoteDraft()
    let timeline = Timeline()
    outgoing.stub { stubs in
      stubs.createVoiceMessage = { message, _ in
        timeline.record("rows")
        return message
      }
    }
    transfers.stub { $0.enqueueSend = { _ in timeline.record("hand-over") } }

    // When
    let sent = try await useCase(voiceParams(draft, caption: nil))

    // Then - the draft goes to the repository whole, then the id to the transfer layer
    #expect(timeline.events == ["rows", "hand-over"])
    #expect(outgoing.calls == [.createVoiceMessage(sent, draft: ObjectIdentifier(draft))])
    #expect(transfers.calls == [.enqueueSend(messageId: sent.id)])
    #expect(sent.type == .audio)
    #expect(sent.status == .sending)
    #expect(sent.content == "")
    #expect(sent.conversationId == Self.conversationId)
    #expect(draft.discardCount == 0, "the draft is the message's now, not discarded")
  }

  @Test(
    "should finish a voice note's rows and hand-over when the caller is cancelled in between")
  func cancelledVoiceNoteCaller() async throws {
    // Given - the insert is slow, and the chat is closed while it runs
    let release = TestGate()
    outgoing.stub { stubs in
      stubs.createVoiceMessage = { message, _ in
        try await release.wait()
        return message
      }
    }
    let useCase = useCase
    let params = voiceParams(voiceNoteDraft())
    let caller = Task { try await useCase(params) }
    #expect(await waitUntil { !outgoing.calls.isEmpty })

    // When
    caller.cancel()
    release.open()
    _ = await caller.result

    // Then
    #expect(await waitUntil { !transfers.calls.isEmpty })
    #expect(transfers.calls.count == 1)
  }

  @Test(
    "should refuse a voice note with picked items, in a whistle thread that takes no voice or with a long caption, storing nothing and keeping the draft"
  )
  func voiceNoteRefusals() async throws {
    let draft = voiceNoteDraft()
    var withItems = voiceParams(draft)
    withItems.items = [OutgoingAttachment(sourceUri: Self.source, kind: .file)]
    let refused = [withItems, voiceParams(draft, caption: String(repeating: "x", count: 1_001))]
    for each in refused {
      #expect(await validationField(each) != nil)
    }

    givenWhistle(.supported(receive: [.image], maxBytes: Self.orgMaxBytes))
    #expect(await refusalOf(voiceParams(draft)) == .kindNotAccepted)

    expectNothingStored()
    #expect(draft.discardCount == 0, "the composer still holds it")
  }

  @Test("should pass on the repository's refusal of a draft that is gone, handing nothing over")
  func goneDraft() async throws {
    // Given - discarded, by the composer or the app lock
    outgoing.stub {
      $0.createVoiceMessage = { _, _ in
        throw AppError.validationError(message: "Voice note is gone")
      }
    }

    // When / Then
    #expect(await validationField(voiceParams(voiceNoteDraft())) == .some(nil))
    #expect(transfers.calls.isEmpty)
  }

  // MARK: Whistle threads

  @Test(
    "should send into an active whistle thread what its record takes, under generic names, and announce our features"
  )
  func intoWhistle() async throws {
    // Given - the organisation takes images, voice notes and files up to 100 MiB
    givenWhistle(.supported(receive: [.image, .voice, .file], maxBytes: Self.orgMaxBytes))
    outgoing.stub { $0.paddedSizeOf = { _ in 30_720 } }
    let items = [
      OutgoingAttachment(sourceUri: Self.photo, kind: .image),
      OutgoingAttachment(sourceUri: Self.source, kind: .file, keepOriginalName: true),
    ]

    // When
    let sent = try await useCase(params(items: items))
    let voice = try await useCase(voiceParams(voiceNoteDraft()))

    // Then - the items as given, the names generic unless an item keeps its own
    #expect(createdItems == [items])
    #expect(createdNames == [.generic])
    #expect(createdVoiceMessages == [voice])
    #expect(
      transfers.calls == [.enqueueSend(messageId: sent.id), .enqueueSend(messageId: voice.id)])
  }

  @Test(
    "should refuse anything in a whistle thread whose record lists no attachments, or that has none, or that is not active"
  )
  func whistleTakesNothing() async throws {
    // Unsupported, then nothing stored
    for support in [PeerAttachmentSupport.unsupported, .unknown] {
      givenWhistle(support)
      #expect(await refusalOf(params()) == .notAccepted, "\(support)")
      #expect(await refusalOf(voiceParams(voiceNoteDraft())) == .notAccepted, "\(support)")
    }

    // A pending thread, whatever a record says
    givenWhistle(
      .supported(receive: Set(AttachmentKind.allCases), maxBytes: Self.orgMaxBytes),
      status: .pending)
    #expect(await refusalOf(params()) == .notAccepted)

    expectNothingStored()
  }

  @Test("should refuse in a whistle thread a kind it does not receive")
  func whistleKind() async throws {
    // Given - images only
    givenWhistle(.supported(receive: [.image], maxBytes: Self.orgMaxBytes))

    // Then - a file, and a photo with a file
    #expect(await refusalOf(params()) == .kindNotAccepted)
    #expect(
      await refusalOf(
        params(items: [
          OutgoingAttachment(sourceUri: Self.photo, kind: .image),
          OutgoingAttachment(sourceUri: Self.source, kind: .file),
        ])) == .kindNotAccepted)
    expectNothingStored()
  }

  @Test("should refuse in a whistle thread an item over its max_bytes, and take one at it")
  func whistleMaxBytes() async throws {
    // Given - files up to 1 MiB
    givenWhistle(.supported(receive: [.file, .voice], maxBytes: 1_048_576))

    // Then - a file one byte over, a voice note one byte over
    outgoing.stub { $0.paddedSizeOf = { _ in 1_048_577 } }
    #expect(await refusalOf(params()) == .tooLarge)
    #expect(await refusalOf(voiceParams(voiceNoteDraft(paddedSize: 1_048_577))) == .tooLarge)
    expectNothingStored()

    // When - exactly at it, and a file whose size its provider does not name
    outgoing.stub { $0.paddedSizeOf = { _ in 1_048_576 } }
    _ = try await useCase(params())
    outgoing.stub { $0.paddedSizeOf = { _ in nil } }
    _ = try await useCase(params())
    _ = try await useCase(voiceParams(voiceNoteDraft(paddedSize: 1_048_576)))

    // Then
    #expect(transfers.calls.count == 3)
  }

  @Test("should refuse in a whistle thread a photo sent as a file, even where it takes files")
  func whistlePhotoAsFile() async throws {
    // Given
    givenWhistle(.supported(receive: [.image, .file], maxBytes: Self.orgMaxBytes))

    // Then
    #expect(
      await refusalOf(
        params(items: [OutgoingAttachment(sourceUri: Self.photo, kind: .file, sentAsFile: true)]))
        == .photoAsFile)
    expectNothingStored()

    // When - the same bytes picked as a document go, with the document warning
    _ = try await useCase(params(items: [OutgoingAttachment(sourceUri: Self.source, kind: .file)]))

    // Then
    #expect(transfers.calls.count == 1)
  }

  @Test("should map every refusal back from the error it is thrown as")
  func refusalsMapBack() {
    for refusal in AttachmentRefusal.allCases {
      #expect(AttachmentRefusal.of(refusal.error()) == refusal)
    }
    #expect(AttachmentRefusal.of(.validationError(message: "Caption is too long")) == nil)
    #expect(AttachmentRefusal.of(.networkError()) == nil)
  }

  // MARK: Fixtures

  private var createdMessages: [Message] {
    outgoing.calls.compactMap { call in
      if case .createMessage(let message, _, _) = call { message } else { nil }
    }
  }

  private var createdItems: [[OutgoingAttachment]] {
    outgoing.calls.compactMap { call in
      if case .createMessage(_, let items, _) = call { items } else { nil }
    }
  }

  private var createdNames: [OutgoingNames] {
    outgoing.calls.compactMap { call in
      if case .createMessage(_, _, let names) = call { names } else { nil }
    }
  }

  private var createdVoiceMessages: [Message] {
    outgoing.calls.compactMap { call in
      if case .createVoiceMessage(let message, _) = call { message } else { nil }
    }
  }

  private func expectNothingStored(sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(createdMessages.isEmpty, sourceLocation: sourceLocation)
    #expect(createdVoiceMessages.isEmpty, sourceLocation: sourceLocation)
    #expect(transfers.calls.isEmpty, sourceLocation: sourceLocation)
  }

  private func givenConversation(_ conversation: Conversation?) {
    messageRepository.stub { stubs in
      stubs.getConversationById = { $0 == Self.conversationId ? conversation : nil }
    }
  }

  private func givenWhistle(
    _ support: PeerAttachmentSupport, status: ConversationStatus = .active
  ) {
    givenConversation(conversation(.whistle, status))
    whistles.stub { stubs in
      stubs.support = { $0 == Self.conversationId ? support : .unknown }
    }
  }

  /// The `field` of the validation error `params` is refused with: `.some(nil)` for one with no
  /// field, nil when it was not refused that way.
  private func validationField(_ params: SendAttachmentsParams) async -> String?? {
    do {
      _ = try await useCase(params)
      Issue.record("expected a refusal")
      return nil
    } catch AppError.validationError(_, _, let field, _) {
      return .some(field)
    } catch {
      Issue.record("expected a validation error, got \(error)")
      return nil
    }
  }

  /// The refusal `params` is thrown out with.
  private func refusalOf(_ params: SendAttachmentsParams) async -> AttachmentRefusal? {
    do {
      _ = try await useCase(params)
      Issue.record("expected a refusal")
      return nil
    } catch let error as AppError {
      #expect(error.kind == .validationError)
      return AttachmentRefusal.of(error)
    } catch {
      Issue.record("expected a validation error, got \(error)")
      return nil
    }
  }

  /// A draft as the composer holds one; the data layer's keeps its file and key behind it.
  private func voiceNoteDraft(paddedSize: Int64 = 30_720) -> FakeVoiceNoteDraft {
    FakeVoiceNoteDraft(durationMs: 7_400, waveform: [1, 2, 3], paddedSize: paddedSize)
  }

  private func voiceParams(_ draft: any VoiceNoteDraft, caption: String? = nil)
    -> SendAttachmentsParams
  {
    SendAttachmentsParams(
      conversationId: Self.conversationId, senderId: Self.ourDid, caption: caption, items: [],
      voiceNote: draft)
  }

  private func params(
    caption: String? = nil,
    items: [OutgoingAttachment] = [OutgoingAttachment(sourceUri: Self.source, kind: .file)],
    viewOnce: Bool = false,
    scheduledAt: Int64? = nil
  ) -> SendAttachmentsParams {
    SendAttachmentsParams(
      conversationId: Self.conversationId, senderId: Self.ourDid, caption: caption, items: items,
      viewOnce: viewOnce, scheduledAt: scheduledAt)
  }

  private func conversation(_ type: ConversationType, _ status: ConversationStatus = .active)
    -> Conversation
  {
    Conversation(
      id: Self.conversationId, name: nil, participants: [], lastMessage: nil, unreadCount: 0,
      isPinned: false, createdAt: 0, updatedAt: 0, type: type, status: status,
      avatarUrl: nil)
  }
}
