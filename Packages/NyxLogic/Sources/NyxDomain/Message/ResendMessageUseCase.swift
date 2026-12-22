import NyxFoundation

/// Re-sends one message that is sitting in `MessageStatus.failed`, or a group message that reached
/// somebody and still owes a copy to a member whose copy failed: nyx-android's
/// `ResendMessageUseCase`.
///
/// The message keeps its id, content and timestamp and travels the same envelope and fan-out path
/// as the original attempt; only its status moves `FAILED -> SENDING -> SENT | FAILED`, or on to
/// `DELIVERED` when the recipient's receipt reaches the row before the send path settles it.
///
/// A receipt can also settle the `FAILED` row itself, in a direct or whistle conversation, while
/// the user is about to retry it: the attempt was marked failed after its frame had left, and the
/// recipient's receipt moves it `FAILED -> DELIVERED` (`MessageRepository.markDelivered`). A
/// receipt that lands before the pre-read below leaves the row no longer `FAILED`, so the resend
/// returns a failure and sends nothing. One that lands between the pre-read and the repository's
/// claim wins that claim, and the message comes back `DELIVERED` without going on the wire, which
/// counts as success.
///
/// A group message that is `SENT` or `DELIVERED` with failed recipients who are still members
/// (`docs/protocols/groups.md`, "Reliability") goes again to those recipients only, under the same
/// id, and keeps its status (`MessageRepository.resendToFailedRecipients`). The outbox lists such
/// messages beside the `FAILED` ones.
///
/// Every request is honoured: the budget that stops the app replaying a dead message forever
/// belongs to `RetryFailedMessagesUseCase`, because it governs the automatic sweep. A user tapping
/// retry has made a fresh decision, and a retry button that quietly does nothing is worse than one
/// that fails again.
///
/// ## Why the app holds one
/// Two callers can aim at the same message at once: the user tapping retry, and the sweep that runs
/// when the socket comes back. Serializing every resend behind one lock means the loser of that
/// race finds the message already `SENT` and no-ops, instead of putting a second copy on the wire.
public final class ResendMessageUseCase: Sendable {
  /// Where a resend that did not fail left the message.
  public enum Outcome: String, Sendable, Hashable, CaseIterable {
    /// `SENT`, or `DELIVERED` when the receipt beat the settle or the claim.
    case sent = "SENT"

    /// Still `SENDING`: an attachment message with an item to prepare or upload, handed to a
    /// transfer job (`docs/protocols/attachments.md`, "On the device"). It is not sent yet, and the
    /// job can still fail it.
    case inTransfer = "IN_TRANSFER"
  }

  /// Why a resend did not happen or did not get through: Android's exceptions, one case per
  /// message.
  public enum Failure: Error, Sendable, Hashable, CustomStringConvertible {
    /// A blank id.
    case messageIdRequired
    /// No such message, before or after the claim.
    case messageGone
    /// A group message's replay to its failed recipients left one still owed a copy: Android's
    /// `IOException`.
    case notDeliveredToEveryRecipient
    /// The message is not `FAILED` and owes no recipient a copy: Android's
    /// `IllegalStateException`.
    case notAwaitingRetry
    /// The message came back `FAILED`.
    case notDelivered

    public var description: String {
      switch self {
      case .messageIdRequired: "Message id is required"
      case .messageGone: "Message no longer exists"
      case .notDeliveredToEveryRecipient: "Message could not be delivered to every recipient"
      case .notAwaitingRetry: "Message is not awaiting a retry"
      case .notDelivered: "Message could not be delivered"
      }
    }
  }

  private let messageRepository: any MessageRepository
  private let log: NyxLog

  /// Serializes every resend, whoever asked for it.
  private let sendLock = AsyncLock()

  public convenience init(messageRepository: any MessageRepository) {
    self.init(messageRepository: messageRepository, log: NyxLog(.chat))
  }

  init(messageRepository: any MessageRepository, log: NyxLog) {
    self.messageRepository = messageRepository
    self.log = log
  }

  /// Re-sends the failed message `messageId`.
  ///
  /// - Returns: Success once the message reaches `SENT` (or `DELIVERED`, when the receipt beat the
  ///   settle or the claim), as `.sent`, otherwise a failure describing why it did not; a text is
  ///   never left in `SENDING`. An attachment message with an item still to prepare or upload comes
  ///   back `SENDING`, handed to a transfer job, as `.inTransfer`. One whose blob is past its
  /// replay window is replaced by a new message (`docs/protocols/attachments.md`, "Lifetimes"); the
  /// outcome is that new message's, and a second resend of the old one fails as gone. A message
  /// that is no longer `FAILED` when this starts, including one a receipt has already moved to
  /// `DELIVERED`, is a failure that sends nothing, unless it is a group message with failed
  /// recipients: success once every one of them took its copy, a failure while one is still owed.
  /// An error the repository throws is logged and returned as the failure.
  ///
  /// The user's Retry: the message goes without the time it was written, and the receiver files it
  /// when it arrives, where it is seen. The outbox sends with `replay(_:)`.
  /// - Throws: `CancellationError` only.
  public func callAsFunction(_ messageId: String) async throws
    -> Swift.Result<Outcome, any Error>
  {
    try await retry(messageId, byUser: true)
  }

  /// The outbox's replay of `messageId`, settled as `callAsFunction(_:)` settles: it carries the
  /// time the message was written.
  ///
  /// - Throws: `CancellationError` only.
  public func replay(_ messageId: String) async throws -> Swift.Result<Outcome, any Error> {
    try await retry(messageId, byUser: false)
  }

  private func retry(_ messageId: String, byUser: Bool) async throws
    -> Swift.Result<Outcome, any Error>
  {
    do {
      return try await sendLock.withLock { try await resend(messageId, byUser: byUser) }
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // Message ids are local UUIDs, so the id itself would be safe to log; the content and the
      // recipient are what must never reach here.
      log.warning("Resend failed: \(errorTypeName(error))")
      return .failure(error)
    }
  }

  private func resend(_ messageId: String, byUser: Bool) async throws
    -> Swift.Result<Outcome, any Error>
  {
    if messageId.isBlank {
      return .failure(Failure.messageIdRequired)
    }

    guard let existing = try await messageRepository.getMessage(messageId: messageId) else {
      return .failure(Failure.messageGone)
    }

    if existing.status != .failed {
      // A group message that reached somebody goes again to the members it did not reach;
      // anything else, someone got there first, most often the sweep and a user tap landing
      // together.
      return
        switch try await messageRepository.resendToFailedRecipients(
          messageId: messageId, byUser: byUser)
      {
      case true?: .success(.sent)
      case false?: .failure(Failure.notDeliveredToEveryRecipient)
      case nil: .failure(Failure.notAwaitingRetry)
      }
    }

    guard
      let settled = try await messageRepository.resendMessage(messageId: messageId, byUser: byUser)
    else {
      return .failure(Failure.messageGone)
    }
    return outcomeOf(settled)
  }

  /// Sends a message written offline that is still `SENDING`
  /// (`MessageRepository.heldOfflineMessages()`), from that status: it never reads `FAILED` on the
  /// way. Settles as `callAsFunction(_:)` does.
  ///
  /// - Throws: `CancellationError` only.
  public func resendHeld(_ messageId: String) async throws -> Swift.Result<Outcome, any Error> {
    do {
      return try await sendLock.withLock {
        guard let settled = try await messageRepository.resendHeld(messageId: messageId) else {
          return .failure(Failure.messageGone)
        }
        return outcomeOf(settled)
      }
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.warning("Resend of a held message failed: \(errorTypeName(error))")
      return .failure(error)
    }
  }

  private func outcomeOf(_ settled: Message) -> Swift.Result<Outcome, any Error> {
    switch settled.status {
    case .failed: .failure(Failure.notDelivered)
    case .sending: .success(.inTransfer)
    case .sent, .delivered, .read: .success(.sent)
    // A claim from `failed` or `sending` never ends in a row that waits for its time
    case .scheduled: .failure(Failure.notAwaitingRetry)
    }
  }
}
