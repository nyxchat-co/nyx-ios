import Foundation
import NyxFoundation
import NyxProtocol

/// Observes the incoming connection invitations the user has not answered yet, which the accept
/// sheet shows one at a time after the PIN.
public struct ObservePendingInvitationsUseCase: Sendable {
  private let inviteRepository: any InviteRepository

  public init(inviteRepository: any InviteRepository) {
    self.inviteRepository = inviteRepository
  }

  public func callAsFunction() -> AsyncThrowingStream<[ConnectionInvitation], any Error> {
    inviteRepository.observePendingInvitations()
  }
}

/// The user's "ignore" on a connection invitation: the stored invitation is removed, so it is not
/// offered again. Nothing goes back on the wire.
public struct DismissPendingInvitationUseCase: Sendable {
  private let inviteRepository: any InviteRepository

  public init(inviteRepository: any InviteRepository) {
    self.inviteRepository = inviteRepository
  }

  public func callAsFunction(_ invitation: ConnectionInvitation) async throws {
    // Declining a request made with a one-time word code also ends that code: it answers no one
    // else, and no frame tells the requester (a decline looks like no answer)
    if invitation.fromCode {
      try await inviteRepository.declineCodeRequest(nonce: invitation.inviteId)
    }
    try await inviteRepository.removePendingInvitation(
      inviteId: invitation.inviteId, senderDid: invitation.senderDid)
  }
}

/// Sends the AUTH message to a scanned contact.
public struct SendAuthMessageUseCase: Sendable {
  private let inviteRepository: any InviteRepository

  public init(inviteRepository: any InviteRepository) {
    self.inviteRepository = inviteRepository
  }

  /// Sends the AUTH message that establishes the connection with a scanned contact.
  ///
  /// - Parameters:
  ///   - myDid: my DID generated for this contact.
  ///   - contactDid: the contact's DID from the scanned QR code.
  /// - Returns: the response, or the failure: `AppError.validationError` for a blank DID, which
  ///   reaches no repository.
  /// - Throws: `CancellationError` when the send was cancelled, so the caller stops with it rather
  ///   than carrying on with a failed result.
  public func callAsFunction(myDid: String, contactDid: String) async throws -> Result<
    String, any Error
  > {
    if myDid.isBlank {
      return .failure(AppError.validationError(message: "My DID cannot be empty"))
    }

    if contactDid.isBlank {
      return .failure(AppError.validationError(message: "Contact DID cannot be empty"))
    }

    return try rethrowingCancellation(
      await inviteRepository.sendAuthMessage(myDid: myDid, contactDid: contactDid))
  }
}

extension SendAuthMessageUseCase {
  /// AUTH for `myDid` before there is a contact to name: a word code's requester registers its DID
  /// first, and learns whose code it takes only from the slot.
  public func advertise(myDid: String) async throws -> Result<String, any Error> {
    try await self(myDid: myDid, contactDid: "-")
  }
}

/// Sends the INVITE message to a scanned contact.
public struct SendInviteMessageUseCase: Sendable {
  /// The longest contact name, in UTF-16 code units.
  private static let maxContactNameLength = 50

  private let inviteRepository: any InviteRepository
  private let newContactRings: (any NewContactRings)?

  public init(
    inviteRepository: any InviteRepository, newContactRings: (any NewContactRings)? = nil
  ) {
    self.inviteRepository = inviteRepository
    self.newContactRings = newContactRings
  }

  /// Sends the INVITE message, with the nonce and my name, to a scanned contact.
  ///
  /// - Parameters:
  ///   - myDid: my DID generated for this contact.
  ///   - contactDid: the contact's DID from the scanned QR code.
  ///   - nonce: the nonce from the scanned QR code.
  ///   - contactName: my name, sent to the contact.
  ///   - keys: the `rk` of the scanned QR code: the contact's keys but for the ML-KEM key, which is
  ///     fetched and checked against `kh`.
  ///   - kem: the ML-KEM key a one-time word code carried; nil for a QR code, whose key is fetched.
  ///   - note: the optional note of a word-code request.
  /// - Returns: the response, or the failure: `AppError.validationError` for a blank field or a
  ///   name over 50 UTF-16 code units, which reaches no repository.
  /// - Throws: `CancellationError` when the send was cancelled: the caller's task is gone, and
  ///   reporting a failure would let it carry on as if it were not.
  public func callAsFunction(
    myDid: String, contactDid: String, nonce: String, contactName: String, keys: InviteKeys,
    kem: Data? = nil, note: String? = nil
  ) async throws -> Result<String, any Error> {
    if myDid.isBlank {
      return .failure(AppError.validationError(message: "My DID cannot be empty"))
    }

    if contactDid.isBlank {
      return .failure(AppError.validationError(message: "Contact DID cannot be empty"))
    }

    if nonce.isBlank {
      return .failure(AppError.validationError(message: "Nonce cannot be empty"))
    }

    if contactName.isBlank {
      return .failure(AppError.validationError(message: "Contact name cannot be empty"))
    }

    if contactName.kotlinLength > Self.maxContactNameLength {
      return .failure(AppError.validationError(message: "Contact name too long"))
    }

    let result = try rethrowingCancellation(
      await inviteRepository.sendInviteMessage(
        myDid: myDid, contactDid: contactDid, nonce: nonce, contactName: contactName,
        keys: keys, kem: kem, note: note))
    // The chat stands now and waits for the answer; one whose invite did not go is deleted by
    // the caller
    switch result {
    case .success: await newContactRings?.contactWaiting(ownDid: myDid)
    case .failure(let error) where error is SendUnconfirmedError:
      await newContactRings?.contactWaiting(ownDid: myDid)
    case .failure: break
    }
    return result
  }
}

/// `result`, or the `CancellationError` it failed with thrown: the repository reports a cancelled
/// send as a failure, where Android's throws `CancellationException` past the use case's catch.
private func rethrowingCancellation(_ result: Result<String, any Error>) throws -> Result<
  String, any Error
> {
  if case .failure(let error) = result, let cancellation = error as? CancellationError {
    throw cancellation
  }
  return result
}

/// Generates the pairwise DID this device uses with one contact: nyx-android's
/// `GeneratePairwiseDidUseCase`. A fresh DID, separate from the server DID the WebSocket
/// authenticates with, whose DIDComm service routes through the mediator.
public struct GeneratePairwiseDidUseCase: Sendable {
  private let naviaRepository: any NaviaRepository

  public init(naviaRepository: any NaviaRepository) {
    self.naviaRepository = naviaRepository
  }

  /// - Parameters:
  ///   - serviceEndpoint: the mediator URI written into the DID's service.
  ///   - routingKeys: the mediator keys messages to this DID are forwarded through.
  /// - Returns: the generated DID, or the error Navia reported.
  public func callAsFunction(serviceEndpoint: String, routingKeys: [String]) async -> AppResult<
    String
  > {
    await naviaRepository.generateDID(serviceEndpoint: serviceEndpoint, routingKeys: routingKeys)
  }
}

/// Returns the service endpoint written into the DIDs this device mints for the mediator
/// (`GeneratePairwiseDidUseCase`), or nil when the build has no mediator URL: nyx-android's
/// `GetMediatorServiceEndpointUseCase`.
public struct GetMediatorServiceEndpointUseCase: NoParamsSyncUseCase {
  private let mediatorEndpointRepository: any MediatorEndpointRepository

  public init(mediatorEndpointRepository: any MediatorEndpointRepository) {
    self.mediatorEndpointRepository = mediatorEndpointRepository
  }

  public func callAsFunction() -> String? {
    mediatorEndpointRepository.getServiceEndpoint()
  }
}

/// Accepts a connection invitation.
///
/// Failures are typed rather than carried as message strings: the app ships eleven locales, so the
/// wording of a refusal belongs to the UI layer and only the reason crosses this boundary.
public struct AcceptInvitationUseCase: Sendable {
  /// How an accept ended.
  public enum Result: Sendable, Hashable {
    case success(conversationId: String)
    /// The invitation failed validation: see `InvitationRejectionReason`.
    case rejected(reason: InvitationRejectionReason)
    /// The accept needs the connection to the mediator, and there is none. Nothing was sent.
    case needsConnection
    /// Something else went wrong. `message` is for logs, never for display.
    case error(message: String?)
  }

  private let inviteRepository: any InviteRepository
  private let owePeerProfile: OwePeerProfileUseCase?

  /// `owePeerProfile` owes our name to the peer once the chat is active; nil sends none.
  public init(
    inviteRepository: any InviteRepository, owePeerProfile: OwePeerProfileUseCase? = nil
  ) {
    self.inviteRepository = inviteRepository
    self.owePeerProfile = owePeerProfile
  }

  /// Accepts a connection invitation.
  ///
  /// On success the conversation is active.
  ///
  /// - Returns: `.success` with the new conversation id, or a typed failure.
  /// - Throws: `CancellationError` only.
  public func callAsFunction(_ request: AcceptInvitationRequest) async throws -> Result {
    if request.inviteId.isBlank {
      return .error(message: "Invite ID cannot be empty")
    }

    if request.senderDid.isBlank {
      return .error(message: "Sender DID cannot be empty")
    }

    do {
      switch try await inviteRepository.acceptInvitation(request) {
      case .success(let conversationId):
        await owePeerProfile?(conversationId, handshake: true)
        return .success(conversationId: conversationId)
      case .rejected(let reason):
        return .rejected(reason: reason)
      case .needsConnection:
        return .needsConnection
      case .failed(let message):
        return .error(message: message)
      }
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      return .error(message: throwableMessage(error))
    }
  }
}
