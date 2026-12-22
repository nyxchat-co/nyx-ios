import NyxDomain
import NyxProtocol
import os

/// An in-memory `OutgoingAttachments` for the tests of the message repository: every call is
/// recorded in `calls`, and each answers with its stub in `Stubs`, which a test replaces through
/// `stub(_:)`.
///
/// Unstubbed, it is nyx-android's `NoOutgoingAttachments`: no message has attachment items, so
/// every send, resend, sweep and delete takes the text path, and the two members only an
/// attachment message reaches fail with a `TestFailure`.
public final class FakeOutgoingAttachments: OutgoingAttachments {
  /// One call, with the id or the ids it was for.
  public enum Call: Hashable, Sendable {
    case hasItems(String)
    case descriptorReplayable(String)
    case replayOf(String)
    case resumeClaimed(String)
    case resendAsNew(String)
    case cancel(String)
    case deleteItemsOf(String)
    case payloadOf(
      messageId: String, caption: String, recipientDids: [String],
      conversationType: ConversationType, timer: ChatTimer?, viewOnce: Bool)
    case staleState(String)
    case failForLostSource(String)
    case localFilesOf(String)
    case deleteLocalFiles([String])
    case pickedSourcesOf(String)
    case releaseSources([String])
  }

  /// What each member answers.
  public struct Stubs: Sendable {
    public var hasItems: @Sendable (_ messageId: String) async throws -> Bool = { _ in false }
    public var descriptorReplayable: @Sendable (_ messageId: String) async throws -> Bool = { _ in
      true
    }
    public var replayOf: @Sendable (_ messageId: String) async throws -> OutboxReplay = { _ in
      .send
    }
    public var resumeClaimed: @Sendable (_ messageId: String) async throws -> ResendStep = { _ in
      throw TestFailure("no attachment message")
    }
    public var resendAsNew: @Sendable (_ messageId: String) async throws -> String? = { _ in
      throw TestFailure("no attachment message")
    }
    public var cancel: @Sendable (_ messageId: String) async throws -> Bool = { _ in false }
    public var deleteItemsOf: @Sendable (_ messageId: String) async throws -> [String] = { _ in [] }
    public var payloadOf:
      @Sendable (
        _ messageId: String, _ caption: String, _ recipientDids: [String],
        _ conversationType: ConversationType, _ timer: ChatTimer?, _ viewOnce: Bool
      ) async throws -> AttachmentPayload? = { _, _, _, _, _, _ in nil }
    public var staleState: @Sendable (_ messageId: String) async throws -> StaleAttachments = {
      _ in .none
    }
    public var failForLostSource: @Sendable (_ messageId: String) async throws -> Bool = { _ in
      false
    }
    public var localFilesOf: @Sendable (_ conversationId: String) async throws -> [String] = { _ in
      []
    }
    public var deleteLocalFiles: @Sendable (_ localFiles: [String]) async throws -> Void = { _ in }
    public var pickedSourcesOf: @Sendable (_ conversationId: String) async throws -> [String] = {
      _ in []
    }
    public var releaseSources: @Sendable (_ sourceUris: [String]) -> Void = { _ in }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  /// Every call so far, in order.
  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func hasItems(_ messageId: String) async throws -> Bool {
    try await state.record(.hasItems(messageId), \.hasItems)(messageId)
  }

  public func descriptorReplayable(_ messageId: String) async throws -> Bool {
    try await state.record(.descriptorReplayable(messageId), \.descriptorReplayable)(messageId)
  }

  public func replayOf(_ messageId: String) async throws -> OutboxReplay {
    try await state.record(.replayOf(messageId), \.replayOf)(messageId)
  }

  public func resumeClaimed(_ messageId: String) async throws -> ResendStep {
    try await state.record(.resumeClaimed(messageId), \.resumeClaimed)(messageId)
  }

  public func resendAsNew(_ messageId: String) async throws -> String? {
    try await state.record(.resendAsNew(messageId), \.resendAsNew)(messageId)
  }

  public func cancel(_ messageId: String) async throws -> Bool {
    try await state.record(.cancel(messageId), \.cancel)(messageId)
  }

  public func deleteItemsOf(_ messageId: String) async throws -> [String] {
    try await state.record(.deleteItemsOf(messageId), \.deleteItemsOf)(messageId)
  }

  public func payloadOf(
    _ messageId: String, caption: String, recipientDids: [String],
    conversationType: ConversationType, timer: ChatTimer?, viewOnce: Bool
  ) async throws -> AttachmentPayload? {
    try await state.record(
      .payloadOf(
        messageId: messageId, caption: caption, recipientDids: recipientDids,
        conversationType: conversationType, timer: timer, viewOnce: viewOnce),
      \.payloadOf)(messageId, caption, recipientDids, conversationType, timer, viewOnce)
  }

  public func staleState(_ messageId: String) async throws -> StaleAttachments {
    try await state.record(.staleState(messageId), \.staleState)(messageId)
  }

  public func failForLostSource(_ messageId: String) async throws -> Bool {
    try await state.record(.failForLostSource(messageId), \.failForLostSource)(messageId)
  }

  public func localFilesOf(_ conversationId: String) async throws -> [String] {
    try await state.record(.localFilesOf(conversationId), \.localFilesOf)(conversationId)
  }

  public func deleteLocalFiles(_ localFiles: [String]) async throws {
    try await state.record(.deleteLocalFiles(localFiles), \.deleteLocalFiles)(localFiles)
  }

  public func pickedSourcesOf(_ conversationId: String) async throws -> [String] {
    try await state.record(.pickedSourcesOf(conversationId), \.pickedSourcesOf)(conversationId)
  }

  public func releaseSources(_ sourceUris: [String]) {
    state.record(.releaseSources(sourceUris), \.releaseSources)(sourceUris)
  }
}
