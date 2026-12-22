import NyxFoundation
import NyxProtocol

/// Closes a whistle from the source side.
public struct CloseWhistleUseCase: Sendable {
  private let whistleRepository: any WhistleRepository

  public init(whistleRepository: any WhistleRepository) {
    self.whistleRepository = whistleRepository
  }

  /// Closes `conversationId` with `reason`, `source_left` unless stated otherwise.
  ///
  /// - Returns: the repository's result, or `AppError.validationError` for a blank conversation
  ///   id, which reaches no repository.
  public func callAsFunction(
    conversationId: String, reason: WhistleCloseReason = .sourceLeft
  ) async -> AppResult<Void> {
    if conversationId.isBlank {
      return .error(.validationError(message: "Conversation id is required"))
    }
    return await whistleRepository.closeWhistle(conversationId: conversationId, reason: reason)
  }
}

/// Opens a whistle to an organisation with the source's first message: nyx-android's
/// `OpenWhistleUseCase`.
///
/// `expectedDid` is the opener DID of the directory entry the user actually saw (from the
/// verified, cached list); the repository re-fetches the entry and refuses to open when the DID
/// differs (`docs/protocols/whistles.md`, "Signed directory").
///
/// `firstMessage` is measured and handed over as `MessageText.sendable(_:)` makes it: U+0000
/// removed, then trimmed. A draft of only U+0000 and whitespace is refused as empty here, before
/// the repository, and the limit counts only what actually leaves (`docs/protocols/whistles.md`,
/// "Messages, receipts and the ratchet", the whistles protocol).
///
/// The call can wait for several seconds (`AppConstants.WebSocket.sendWaitForAuth`) before any
/// work starts: the repository waits, bounded, for a socket that is re-authenticating after a
/// drop, and answers with `AppError.networkError` when it does not come back in time. Callers keep
/// their sending state up for the whole call.
public struct OpenWhistleUseCase: Sendable {
  /// `docs/protocols/whistles.md`, "Handshake messages": `text` is at most 16 000 characters, the
  /// limit thread messages share.
  public static let maxFirstMessageLength = MessageText.maxWhistleTextLength

  private let whistleRepository: any WhistleRepository

  public init(whistleRepository: any WhistleRepository) {
    self.whistleRepository = whistleRepository
  }

  /// - Returns: the id of the new `WHISTLE` conversation to navigate to, or
  ///   `AppError.validationError` for a blank organisation id or DID, or a first message that is
  ///   empty or too long once made sendable, which reach no repository.
  public func callAsFunction(
    orgId: String, expectedDid: String, firstMessage: String
  ) async -> AppResult<String> {
    let text = MessageText.sendable(firstMessage)
    if orgId.isBlank {
      return .error(.validationError(message: "Organisation id is required"))
    }
    if expectedDid.isBlank {
      return .error(.validationError(message: "Organisation DID is required"))
    }
    if text.isEmpty {
      return .error(.validationError(message: "First message is required"))
    }
    if text.kotlinLength > Self.maxFirstMessageLength {
      return .error(.validationError(message: "First message is too long"))
    }
    return await whistleRepository.openWhistle(
      orgId: orgId, expectedDid: expectedDid, firstMessage: text)
  }
}

/// Revalidates the organisation directory.
public struct RefreshOrgDirectoryUseCase: Sendable {
  private let orgDirectoryRepository: any OrgDirectoryRepository

  public init(orgDirectoryRepository: any OrgDirectoryRepository) {
    self.orgDirectoryRepository = orgDirectoryRepository
  }

  /// `OrgDirectoryRepository.refresh(force:)`; `force` bypasses the 15-minute throttle.
  public func callAsFunction(force: Bool = false) async -> AppResult<OrgDirectory> {
    await orgDirectoryRepository.refresh(force: force)
  }
}

/// Streams the last verified organisation directory, nil until the first load: nyx-android's
/// `ObserveOrgDirectoryUseCase`.
public struct ObserveOrgDirectoryUseCase: Sendable {
  private let orgDirectoryRepository: any OrgDirectoryRepository

  public init(orgDirectoryRepository: any OrgDirectoryRepository) {
    self.orgDirectoryRepository = orgDirectoryRepository
  }

  /// Hot, as `OrgDirectoryRepository.observeDirectory()`.
  public func callAsFunction() -> AsyncStream<OrgDirectory?> {
    orgDirectoryRepository.observeDirectory()
  }
}
