@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import NyxProtocol

/// `NaviaRepository` over `NaviaManager`: the port of nyx-android's
/// `data/repository/NaviaRepositoryImpl.kt`, with its error mapping.
///
/// A `DidCommError` becomes the `AppError` of its kind (`mapNaviaError`), any other failure the
/// operation's own `AppError` with Android's `"Failed to …: <type>"` text. Each error names the
/// failure's type (a `DidCommError`'s case, otherwise the error's type), never its message, and
/// carries no cause: Navia's text can quote DIDs, and callers log these errors. Android rethrows a
/// `CancellationException` from the manager; this protocol's members do not throw, so a cancelled
/// caller gets the operation's `AppError` instead, the one that carries a cause: the
/// `CancellationError`, which tells it from a failure.
public final class NaviaRepositoryImpl: NaviaRepository {
  private let naviaManager: NaviaManager

  public init(naviaManager: NaviaManager) {
    self.naviaManager = naviaManager
  }

  public func generateDID(serviceEndpoint: String, routingKeys: [String]) async
    -> AppResult<String>
  {
    do {
      return .success(
        try await naviaManager.generateDid(uri: serviceEndpoint, routingKeys: routingKeys))
    } catch {
      return .error(
        Self.mapped(error) { .generalError(message: "Failed to generate DID: \($0)", cause: $1) })
    }
  }

  public func generateWhistleDID(serviceEndpoint: String, routingKeys: [String]) async
    -> AppResult<String>
  {
    do {
      return .success(
        try await naviaManager.generateWhistleDid(uri: serviceEndpoint, routingKeys: routingKeys))
    } catch {
      return .error(
        Self.mapped(error) {
          .generalError(message: "Failed to generate a whistle DID: \($0)", cause: $1)
        })
    }
  }

  public func packRouted(_ message: String, senderDID: String, recipientDID: String) async
    -> AppResult<RoutedFrame>
  {
    do {
      return .success(
        try await naviaManager.packRouted(message, from: senderDID, to: recipientDID))
    } catch is ForeignMediatorError {
      return .error(.validationError(message: "Recipient names another mediator"))
    } catch {
      return .error(
        Self.mapped(error) { .generalError(message: "Failed to pack message: \($0)", cause: $1) })
    }
  }

  public func storeSecureData(category: String, key: String, value: String) async
    -> AppResult<Void>
  {
    do {
      try await naviaManager.insert(category: category, key: key, value: value)
      return .success(())
    } catch {
      return .error(
        Self.mapped(error) { .databaseError(message: "Failed to store data: \($0)", cause: $1) })
    }
  }

  /// The value, or nil when Navia reports the entry missing (a `DidCommError` whose message says
  /// `not found`, in any case). Navia answers a missing entry with empty text, which is a success
  /// with empty text here, as on Android.
  public func getSecureData(category: String, key: String) async -> AppResult<String?> {
    do {
      return .success(try await naviaManager.get(category: category, key: key))
    } catch let error as DidCommError where error.saysNotFound {
      return .success(nil)
    } catch {
      return .error(
        Self.mapped(error) { .databaseError(message: "Failed to retrieve data: \($0)", cause: $1) }
      )
    }
  }

  public func updateSecureData(category: String, key: String, value: String) async
    -> AppResult<Void>
  {
    do {
      try await naviaManager.update(category: category, key: key, value: value)
      return .success(())
    } catch {
      return .error(
        Self.mapped(error) { .databaseError(message: "Failed to update data: \($0)", cause: $1) })
    }
  }

  public func removeSecureData(category: String, key: String) async -> AppResult<Void> {
    do {
      try await naviaManager.remove(category: category, key: key)
      return .success(())
    } catch {
      return .error(
        Self.mapped(error) { .databaseError(message: "Failed to remove data: \($0)", cause: $1) })
    }
  }

  /// Hands straight to `NaviaManager.initialize()`, which already wraps every failure in a
  /// `NaviaInitializationError`; the error reaches the caller unchanged, so the caller owns the
  /// error state.
  public func initialize() async throws {
    try await naviaManager.initialize()
  }

  public func isInitialized() async -> Bool {
    await naviaManager.isInitialized()
  }

  public func close() async {
    await naviaManager.close()
  }

  public func mintRatchetBundle(did: String) async -> AppResult<PeerBundle> {
    do {
      return .success(try await naviaManager.mintRatchetBundle(did))
    } catch {
      return .error(
        .generalError(
          message: "Failed to mint a ratchet bundle: \(logName(of: error))",
          cause: error is CancellationError ? error : nil))
    }
  }

  public func ratchetPeersAdded(ourGroupDid: String, memberDids: [String]) async {
    do {
      try await naviaManager.ratchetPeersAdded(ourGroupDid: ourGroupDid, memberDids: memberDids)
    } catch {
      NyxLog(.navia).warning("Group sessions were not started (\(logName(of: error)))")
    }
  }

  public func ratchetPeersRemoved(ourGroupDid: String, memberDids: [String]) async {
    do {
      try await naviaManager.ratchetPeersRemoved(ourGroupDid: ourGroupDid, memberDids: memberDids)
    } catch {
      NyxLog(.navia).warning("Group sessions were not dropped (\(logName(of: error)))")
    }
  }

  public func startRatchetSession(ourDid: String, peerDid: String, bundle: PeerBundle) async
    -> AppResult<Void>
  {
    do {
      try await naviaManager.startRatchetSession(ourDid: ourDid, peerDid: peerDid, bundle: bundle)
      return .success(())
    } catch let error as RatchetCryptoError where error.refusesBundle {
      // The engine's refusal of the bundle itself is final; any other failure may pass
      return .error(.validationError(message: "The ratchet bundle was refused"))
    } catch {
      return .error(
        .generalError(
          message: "Failed to start a ratchet session: \(logName(of: error))",
          cause: Self.ratchetCause(error)))
    }
  }

  public func rebindRatchetPeer(
    ourDid: String, oldPeerDid: String, newPeerDid: String, bundle: PeerBundle,
    alongside: @Sendable () async throws -> Void
  ) async -> AppResult<Void> {
    do {
      try await naviaManager.rebindRatchetPeer(
        ourDid: ourDid, oldPeerDid: oldPeerDid, newPeerDid: newPeerDid, bundle: bundle,
        alongside: alongside)
      return .success(())
    } catch let error as RatchetCryptoError where error.refusesBundle {
      return .error(.validationError(message: "The ratchet bundle was refused"))
    } catch {
      return .error(
        .generalError(
          message: "Failed to move a ratchet session: \(logName(of: error))",
          cause: Self.ratchetCause(error)))
    }
  }

  /// What a failed ratchet step keeps of `error`: a cancellation, or the refusal of a busy or
  /// full database, which is no fault of the frame. Nothing of Navia's text.
  private static func ratchetCause(_ error: any Error) -> (any Error)? {
    error is CancellationError ? error : databaseRefusal(in: error)
  }

  /// `error` as the domain sees it: a `DidCommError` through `mapNaviaError(_:)`, any other error
  /// through `otherwise`, which gets the error's type (Kotlin's `${e.javaClass.simpleName}`) and
  /// the cause: the error when it is a `CancellationError`, nil otherwise.
  private static func mapped(
    _ error: any Error,
    otherwise: (String, (any Error)?) -> AppError
  ) -> AppError {
    if let navia = error as? DidCommError { return mapNaviaError(navia) }
    return otherwise(logName(of: error), error is CancellationError ? error : nil)
  }

  /// The domain error of each kind of Navia failure, with Android's texts, each ending in the
  /// case's name (`DatabaseError`) where Android's end in the exception's message. The message
  /// is dropped, and the error itself is no cause of it: the message can quote a DID, a key or a
  /// path. A failure of the store keeps SQLite's code alone (`NaviaStoreError`).
  static func mapNaviaError(_ error: DidCommError) -> AppError {
    let name = error.caseName
    return switch error {
    case .DatabaseError:
      .databaseError(
        message: "Navia database error: \(name)",
        cause: error.sqliteCode.map(NaviaStoreError.init(code:)))
    case .ParsingError: .validationError(message: "Invalid data format: \(name)")
    case .DidGenerationError: .cryptoError(message: "DID generation failed: \(name)")
    case .PackingError: .cryptoError(message: "Message encryption failed: \(name)")
    case .UnpackingError, .SenderNotProven, .Expired, .NotYetValid:
      .cryptoError(message: "Message decryption failed: \(name)")
    case .NotRoutable: .validationError(message: "Recipient is not routable: \(name)")
    case .ValidationError: .validationError(message: "Validation failed: \(name)")
    case .GeneralError: .generalError(message: "Navia operation failed: \(name)")
    }
  }
}
