import NyxFoundation

/// The scanner's question to the code it just read: is it a contact's I already have a chat with?
/// (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet", "Contact verification").
///
/// The code's owner publishes the sealed set of its recognition tags beside the code's ML-KEM key.
/// This device reads the set, as it reads the key, and looks for a tag of a chat of its own. Nothing
/// is sent to the code's DID, so the owner never learns of a scan that matches. The set is read for
/// every scan, whatever chats this device has. A set that cannot be read, or holds no tag of ours,
/// ends with nil, and the invite modal follows as it would have: recognising never blocks the
/// invite.
public struct RecogniseCodeUseCase: Sendable {
  private let verification: any ContactVerificationRepository
  private let inviteRepository: any InviteRepository
  private let log: NyxLog

  public init(
    verification: any ContactVerificationRepository, inviteRepository: any InviteRepository
  ) {
    self.init(
      verification: verification, inviteRepository: inviteRepository, log: NyxLog(.contacts))
  }

  init(
    verification: any ContactVerificationRepository, inviteRepository: any InviteRepository,
    log: NyxLog
  ) {
    self.verification = verification
    self.inviteRepository = inviteRepository
    self.log = log
  }

  /// - Parameters:
  ///   - codeDid: the DID of the scanned code.
  ///   - nonce: the code's nonce.
  ///   - via: the scanner's fresh DID for this scan, which asks for the set.
  /// - Returns: the chat of this device that is the code's owner, or nil.
  /// - Throws: `CancellationError` only.
  public func callAsFunction(codeDid: String, nonce: String, via: String) async throws
    -> KnownChat?
  {
    // Our own code carries the tags of our own chats: reading it back would name one of them
    if let own = try? await inviteRepository.pendingInviteDids(),
      own.contains(where: { $0.isSameText(as: codeDid) })
    {
      return nil
    }
    guard
      let known = await inviteRepository.fetchKnownTags(codeDid: codeDid, nonce: nonce, via: via)
    else { return nil }
    do {
      return try await verification.recognise(
        known: known, codeDid: codeDid, nonce: nonce, excluding: nil, includingBlocked: true)
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.warning("The chats could not be matched against a code: \(errorTypeName(error))")
      return nil
    }
  }
}

/// The scanner's "verified in person" on the chat a camera scan recognised: the chat is marked
/// verified and the contact is told, with a `contact-confirm` in that chat, that its code was read
/// in person. Only a person's tap runs it; recognising a code never does.
public struct ConfirmInPersonUseCase: Sendable {
  private let verification: any ContactVerificationRepository
  private let flushControlOutbox: @Sendable (_ conversationId: String) async -> Void

  public init(
    verification: any ContactVerificationRepository, flushControlOutbox: FlushControlOutboxUseCase
  ) {
    self.verification = verification
    self.flushControlOutbox = { _ = try? await flushControlOutbox(actedIn: $0) }
  }

  /// - Returns: whether the chat was marked and the frame queued.
  /// - Throws: `CancellationError`, or the failure of a database write.
  public func callAsFunction(conversationId: String, codeDid: String, nonce: String) async throws
    -> Bool
  {
    let queued = try await verification.confirmInPerson(
      conversationId: conversationId, codeDid: codeDid, nonce: nonce)
    if queued { Task { [flushControlOutbox] in await flushControlOutbox(conversationId) } }
    return queued
  }
}
