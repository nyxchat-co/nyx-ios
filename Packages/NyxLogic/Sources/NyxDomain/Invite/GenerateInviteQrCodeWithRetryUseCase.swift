import CoreGraphics
import NyxFoundation

/// Generates the invite QR code, retrying a failed attempt: nyx-android's
/// `GenerateInviteQrCodeWithRetryUseCase`. The retries are for network resilience: the invite link
/// needs the mediator, so with no connection it answers `.needsConnection` at once instead of
/// spending them.
public struct GenerateInviteQrCodeWithRetryUseCase: Sendable {
  /// What the attempts came to. Its description is fixed text, since the QR data carries our DID
  /// and our name.
  public enum Result: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    case success(qrCode: CGImage, qrData: String)
    /// `errorType` names the last attempt's failure for the log: its type (`UnknownError` for a
    /// link that came back loading), never its text, which can quote DIDs. The UI shows its own
    /// localized copy.
    case error(errorType: String, attemptsUsed: Int)
    /// The socket is not authenticated: nothing was generated, and a retry would wait for the same
    /// thing.
    case needsConnection
    /// A linked device at Maximum: the main device makes a code only when the person asks it there.
    case mainOnly

    public var description: String {
      switch self {
      case .success: "Success"
      case .needsConnection: "NeedsConnection"
      case .mainOnly: "MainOnly"
      case .error(let errorType, let attemptsUsed):
        "Error(errorType: \(errorType), attemptsUsed: \(attemptsUsed))"
      }
    }

    public var debugDescription: String { description }
  }

  /// How many attempts a call makes unless it says otherwise.
  public static let maxRetries = 3
  /// The wait after the first failed attempt, in milliseconds; each later one waits that many
  /// times longer.
  static let initialRetryDelayMs: Int64 = 1_000
  /// The error type of an attempt whose link came back in no state the call answers.
  static let unknownError = "UnknownError"
  /// The side of the rendered QR code, in pixels.
  static let qrSizePixels = 1_600

  private let inviteRepository: any InviteRepository
  private let qrCodeRenderer: any QrCodeRenderer
  private let requireConnection: RequireConnectionUseCase
  private let relay: (any CodeRelay)?
  private let sleep: @Sendable (Duration) async throws -> Void
  private let log: NyxLog

  public init(
    inviteRepository: any InviteRepository, qrCodeRenderer: any QrCodeRenderer,
    requireConnection: RequireConnectionUseCase, relay: (any CodeRelay)? = nil
  ) {
    self.init(
      inviteRepository: inviteRepository,
      qrCodeRenderer: qrCodeRenderer,
      requireConnection: requireConnection,
      relay: relay,
      sleep: { try await Task.sleep(for: $0) },
      log: NyxLog(.contacts))
  }

  init(
    inviteRepository: any InviteRepository,
    qrCodeRenderer: any QrCodeRenderer,
    requireConnection: RequireConnectionUseCase,
    relay: (any CodeRelay)? = nil,
    sleep: @escaping @Sendable (Duration) async throws -> Void,
    log: NyxLog
  ) {
    self.relay = relay
    self.inviteRepository = inviteRepository
    self.qrCodeRenderer = qrCodeRenderer
    self.requireConnection = requireConnection
    self.sleep = sleep
    self.log = log
  }

  /// Generates the invite QR code, retrying with a growing wait between attempts.
  ///
  /// - Parameters:
  ///   - contactName: the name of the contact the invitation is for.
  ///   - maxRetries: how many attempts to make.
  /// - Returns: the QR code and the data it carries, `.needsConnection` when the socket is not
  ///   authenticated, or the last error with the number of attempts made.
  /// - Throws: `CancellationError` when the caller is cancelled during a wait between attempts,
  ///   or when the repository answers a link request as cancelled (an error whose cause is the
  ///   `CancellationError`, where Android's throws `CancellationException` past the use case): no
  ///   failure is recorded or logged and no attempt follows.
  public func callAsFunction(contactName: String, maxRetries: Int = Self.maxRetries) async throws
    -> Result
  {
    if try await !requireConnection() { return .needsConnection }

    // A linked device holds no root key: the main device makes the code
    if let relay, await relay.isLinked() {
      let shown = await relay.showCode()
      if shown == .mainOnly { return .mainOnly }
      guard case .code(let qrData) = shown,
        let qrCode = try? qrCodeRenderer.render(content: qrData, sizePixels: Self.qrSizePixels)
      else { return .error(errorType: Self.unknownError, attemptsUsed: 1) }
      return .success(qrCode: qrCode, qrData: qrData)
    }

    var lastError: String?
    var attempt = 0

    for currentAttempt in 0..<max(maxRetries, 0) {
      attempt = currentAttempt + 1
      // Not the contact's name: names are relationship metadata.
      log.debug("Attempt \(attempt) of \(maxRetries) to generate the QR code")

      switch try await inviteRepository.generateInviteLink(contactName: contactName)
        .rethrowingCancellation()
      {
      case .success(let qrData):
        do {
          let qrCode = try qrCodeRenderer.render(content: qrData, sizePixels: Self.qrSizePixels)
          log.debug("Generated the QR code on attempt \(attempt)")
          return .success(qrCode: qrCode, qrData: qrData)
        } catch {
          let errorType = errorTypeName(error)
          lastError = errorType
          log.error("QR generation failed on attempt \(attempt): \(errorType)")
        }
      case .error(let error):
        let errorType = errorTypeName(error)
        lastError = errorType
        log.error("Failed to generate invite link on attempt \(attempt): \(errorType)")
        // The mediator would not store the invite key, and the exchange already made its one
        // retry: a new DID per attempt would only leave more behind
        if error.cause is InviteKeyUnavailableError {
          return .error(errorType: errorType, attemptsUsed: attempt)
        }
      case .loading:
        lastError = Self.unknownError
        log.error("Failed to generate invite link on attempt \(attempt): \(Self.unknownError)")
      }

      // No wait after the last attempt.
      if attempt < maxRetries {
        let delayMs = Self.initialRetryDelayMs * Int64(attempt)
        log.debug("Retrying in \(delayMs)ms...")
        try await sleep(.milliseconds(delayMs))
      }
    }

    log.error("Failed to generate the QR code after \(attempt) attempts")
    return .error(errorType: lastError ?? Self.unknownError, attemptsUsed: attempt)
  }
}

extension GenerateInviteQrCodeWithRetryUseCase: UseCase {
  /// The invite QR code for `params`, the contact's name, with the default number of attempts:
  /// Android's `invoke(contactName)`, as the QR code screen calls it.
  ///
  /// - Throws: `CancellationError` only, as `callAsFunction(contactName:maxRetries:)` does.
  public func callAsFunction(_ params: String) async throws -> Result {
    try await self(contactName: params)
  }
}
