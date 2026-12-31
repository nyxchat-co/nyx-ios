import Foundation
import NyxDomain
import NyxProtocol
import os

// In-memory fakes of the attachment repositories the whistle and attachment domain takes beside
// `FakeAttachmentTransferRepository`. Each records its calls in `calls` and answers with its stubs
// in `Stubs`, which a test replaces through `stub(_:)`. A call that carries a JSON body is
// `Equatable` only, as `JSONObject` is.

// MARK: - WhistleAttachmentsRepository

/// An in-memory `WhistleAttachmentsRepository`.
///
/// Unstubbed, a thread takes nothing (`unknown`) and no image was sent.
public final class FakeWhistleAttachmentsRepository: WhistleAttachmentsRepository {
  public enum Call: Equatable, Sendable {
    case observeSupport(conversationId: String)
    case support(conversationId: String)
    case storeFromAccept(conversationId: String, acceptBody: JSONObject)
    case hasSentImage(conversationId: String)
  }

  public struct Stubs: Sendable {
    public var observeSupport:
      @Sendable (_ conversationId: String) -> AsyncThrowingStream<
        PeerAttachmentSupport, any Error
      > = { _ in AsyncThrowingStream { $0.finish() } }
    public var support: @Sendable (_ conversationId: String) async throws -> PeerAttachmentSupport =
      { _ in
        .unknown
      }
    public var storeFromAccept:
      @Sendable (_ conversationId: String, _ acceptBody: JSONObject) async throws -> Void = {
        _, _ in
      }
    public var hasSentImage: @Sendable (_ conversationId: String) async throws -> Bool = { _ in
      false
    }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func observeSupport(conversationId: String) -> AsyncThrowingStream<
    PeerAttachmentSupport, any Error
  > {
    state.record(.observeSupport(conversationId: conversationId), \.observeSupport)(conversationId)
  }

  public func support(conversationId: String) async throws -> PeerAttachmentSupport {
    try await state.record(.support(conversationId: conversationId), \.support)(conversationId)
  }

  public func storeFromAccept(conversationId: String, acceptBody: JSONObject) async throws {
    try await state.record(
      .storeFromAccept(conversationId: conversationId, acceptBody: acceptBody), \.storeFromAccept)(
        conversationId, acceptBody)
  }

  public func hasSentImage(conversationId: String) async throws -> Bool {
    try await state.record(.hasSentImage(conversationId: conversationId), \.hasSentImage)(
      conversationId)
  }
}

// MARK: - IncomingAttachmentRepository

/// An in-memory `IncomingAttachmentRepository`.
///
/// Unstubbed, a descriptor is stored and a fetch status moves every item it names.
public final class FakeIncomingAttachmentRepository: IncomingAttachmentRepository {
  public enum Call: Equatable, Sendable {
    case storeDescriptor(
      conversation: Conversation, messageId: String, wireId: String, senderDid: String,
      body: JSONObject, bodyBytes: Int, receivedAt: Int64)
    case applyFetchStatus(messageId: String, items: [Int: PeerFetchState])
  }

  public struct Stubs: Sendable {
    public var storeDescriptor:
      @Sendable (
        _ conversation: Conversation, _ messageId: String, _ wireId: String, _ senderDid: String,
        _ body: JSONObject, _ bodyBytes: Int, _ receivedAt: Int64
      ) async throws -> DescriptorStoreResult = { _, _, _, _, _, _, _ in .stored }
    public var applyFetchStatus:
      @Sendable (_ messageId: String, _ items: [Int: PeerFetchState]) async throws -> Int = {
        _, items in items.count
      }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func storeDescriptor(
    conversation: Conversation, messageId: String, wireId: String, senderDid: String,
    body: JSONObject, bodyBytes: Int, receivedAt: Int64
  ) async throws -> DescriptorStoreResult {
    let call = Call.storeDescriptor(
      conversation: conversation, messageId: messageId, wireId: wireId, senderDid: senderDid,
      body: body, bodyBytes: bodyBytes, receivedAt: receivedAt)
    return try await state.record(call, \.storeDescriptor)(
      conversation, messageId, wireId, senderDid, body, bodyBytes, receivedAt)
  }

  public func applyFetchStatus(messageId: String, items: [Int: PeerFetchState]) async throws -> Int
  {
    try await state.record(
      .applyFetchStatus(messageId: messageId, items: items), \.applyFetchStatus)(messageId, items)
  }
}

// MARK: - OutgoingAttachmentRepository

/// An in-memory `OutgoingAttachmentRepository`.
///
/// Unstubbed, a message is stored as it was handed over, and no item's padded size is known before
/// it is prepared.
public final class FakeOutgoingAttachmentRepository: OutgoingAttachmentRepository {
  public enum Call: Hashable, Sendable {
    case createMessage(Message, items: [OutgoingAttachment], names: OutgoingNames)
    case createMessages([Message], items: [OutgoingAttachment], names: OutgoingNames)
    case paddedSizeOf(OutgoingAttachment)
    /// The draft by its identity, as a voice note has no value of its own.
    case createVoiceMessage(Message, draft: ObjectIdentifier)
  }

  public struct Stubs: Sendable {
    public var createMessage:
      @Sendable (_ message: Message, _ items: [OutgoingAttachment], _ names: OutgoingNames)
        async throws -> Message = { message, _, _ in message }
    public var createMessages:
      @Sendable (_ messages: [Message], _ items: [OutgoingAttachment], _ names: OutgoingNames)
        async throws -> [Message] = { messages, _, _ in messages }
    public var paddedSizeOf: @Sendable (OutgoingAttachment) async throws -> Int64? = { _ in nil }
    public var createVoiceMessage:
      @Sendable (_ message: Message, _ draft: any VoiceNoteDraft) async throws -> Message = {
        message, _ in message
      }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func createMessage(_ message: Message, items: [OutgoingAttachment], names: OutgoingNames)
    async throws -> Message
  {
    try await state.record(.createMessage(message, items: items, names: names), \.createMessage)(
      message, items, names)
  }

  public func paddedSizeOf(_ item: OutgoingAttachment) async throws -> Int64? {
    try await state.record(.paddedSizeOf(item), \.paddedSizeOf)(item)
  }

  public func createMessages(
    _ messages: [Message], items: [OutgoingAttachment], names: OutgoingNames
  ) async throws -> [Message] {
    try await state.record(
      .createMessages(messages, items: items, names: names), \.createMessages)(
        messages, items, names)
  }

  public func createVoiceMessage(_ message: Message, draft: any VoiceNoteDraft) async throws
    -> Message
  {
    try await state.record(
      .createVoiceMessage(message, draft: ObjectIdentifier(draft)), \.createVoiceMessage)(
        message, draft)
  }
}

// MARK: - PickedSourceRepository

/// An in-memory `PickedSourceRepository`.
///
/// Unstubbed, every source is a still image of unknown size and name, and no video is too long.
public final class FakePickedSourceRepository: PickedSourceRepository {
  public enum Call: Hashable, Sendable {
    case inspect(uri: String)
    case isTooLongVideo(uri: String)
  }

  public struct Stubs: Sendable {
    public var inspect: @Sendable (_ uri: String) async throws -> PickedSource = { _ in
      PickedSource(kind: .stillImage, size: nil)
    }
    public var isTooLongVideo: @Sendable (_ uri: String) async throws -> Bool = { _ in false }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func inspect(uri: String) async throws -> PickedSource {
    try await state.record(.inspect(uri: uri), \.inspect)(uri)
  }

  public func isTooLongVideo(uri: String) async throws -> Bool {
    try await state.record(.isTooLongVideo(uri: uri), \.isTooLongVideo)(uri)
  }
}

// MARK: - AttachmentExportRepository

/// An in-memory `AttachmentExportRepository`.
///
/// Unstubbed, an item offers nothing, and every hand-off and save is refused as not available.
public final class FakeAttachmentExportRepository: AttachmentExportRepository {
  public enum Call: Hashable, Sendable {
    case options(attachmentId: String)
    case deliver(attachmentId: String, action: ExportAction)
    case save(attachmentId: String, documentUri: String)
    case finished(ticket: ExportHandoff)
  }

  public struct Stubs: Sendable {
    public var options: @Sendable (_ attachmentId: String) async throws -> ExportOptions = { _ in
      ExportOptions(actions: [], warning: .none)
    }
    public var deliver:
      @Sendable (_ attachmentId: String, _ action: ExportAction) async throws ->
        ExportAttachmentResult = { _, _ in .refused(reason: .notAvailable) }
    public var save:
      @Sendable (_ attachmentId: String, _ documentUri: String) async throws ->
        ExportAttachmentResult = { _, _ in .refused(reason: .notAvailable) }
    public var finished: @Sendable (_ ticket: ExportHandoff) async throws -> Void = { _ in }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func options(attachmentId: String) async throws -> ExportOptions {
    try await state.record(.options(attachmentId: attachmentId), \.options)(attachmentId)
  }

  public func deliver(attachmentId: String, action: ExportAction) async throws
    -> ExportAttachmentResult
  {
    try await state.record(.deliver(attachmentId: attachmentId, action: action), \.deliver)(
      attachmentId, action)
  }

  public func save(attachmentId: String, documentUri: String) async throws
    -> ExportAttachmentResult
  {
    try await state.record(.save(attachmentId: attachmentId, documentUri: documentUri), \.save)(
      attachmentId, documentUri)
  }

  public func finished(ticket: ExportHandoff) async throws {
    try await state.record(.finished(ticket: ticket), \.finished)(ticket)
  }
}

// MARK: - VoiceNoteDraft

/// A `VoiceNoteDraft` with the values a test gives it, which counts its discards.
public final class FakeVoiceNoteDraft: VoiceNoteDraft {
  public let durationMs: Int64
  public let waveform: [UInt8]
  public let paddedSize: Int64
  public let playbackId: String
  private let discards = OSAllocatedUnfairLock(initialState: 0)

  public init(
    durationMs: Int64 = 3_000, waveform: [UInt8] = [], paddedSize: Int64,
    playbackId: String = "draft-\(UUID().uuidString)"
  ) {
    self.durationMs = durationMs
    self.waveform = waveform
    self.paddedSize = paddedSize
    self.playbackId = playbackId
  }

  /// How many times the draft was discarded.
  public var discardCount: Int { discards.withLock { $0 } }

  public func discard() {
    discards.withLock { $0 += 1 }
  }
}

// MARK: - AutoDownloadPreferences

/// `AutoDownloadPreferences` in memory: Android's `InMemoryAutoDownloadPreferences`, each value as
/// it was stored, by key. The settings repository's tests and the transfer layer's daily counts
/// share it.
public final class InMemoryAutoDownloadPreferences: AutoDownloadPreferences {
  private let stored = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

  public init() {}

  /// The values by key.
  public var values: [String: String] {
    get { stored.withLock { $0 } }
    set { stored.withLock { $0 = newValue } }
  }

  public func getString(_ key: String) -> String? {
    stored.withLock { $0[key] }
  }

  public func putString(_ key: String, _ value: String) {
    stored.withLock { $0[key] = value }
  }

  public func putStrings(_ values: [String: String]) {
    stored.withLock { $0.merge(values) { _, new in new } }
  }
}
