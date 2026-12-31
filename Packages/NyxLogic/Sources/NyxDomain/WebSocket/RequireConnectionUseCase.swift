import NyxFoundation
import NyxL10n

/// The gate for an action that cannot work without the mediator: a new contact, a group, a
/// whistle, an attachment that is not on the phone yet.
/// It does not wait out an outage: a socket that is re-authenticating gets
/// `AppConstants.WebSocket.networkActionGrace`, and past it the action says it needs a connection
/// instead of hanging. The socket decides, not the system's network status.
public struct RequireConnectionUseCase: Sendable {
  private let webSocketRepository: any WebSocketRepository
  private let anonymity: (any MaximumAnonymityRepository)?

  /// With `anonymity` on, the main socket is not what an action waits for: its frames go on the
  /// link of the mailbox they are sent from, and the repository checks that link.
  public init(
    webSocketRepository: any WebSocketRepository, anonymity: (any MaximumAnonymityRepository)? = nil
  ) {
    self.webSocketRepository = webSocketRepository
    self.anonymity = anonymity
  }

  /// Whether Maximum is on, where an act on several chats goes to them a gap apart.
  public var isMaximum: Bool { anonymity?.isOn == true }

  /// The banner's error for an action refused for want of a connection.
  public static var needsConnection: AppError {
    .actionFailed(
      message: "Needs a connection", messageKey: L10nKey.errorNeedsConnection.rawValue)
  }

  /// - Returns: whether the socket is authenticated, or became so within the grace.
  /// - Throws: `CancellationError` only.
  public func callAsFunction() async throws -> Bool {
    if anonymity?.isOn == true { return true }
    return try await webSocketRepository.awaitConnected(
      timeoutMs: AppConstants.WebSocket.networkActionGrace.wholeMilliseconds)
  }
}
