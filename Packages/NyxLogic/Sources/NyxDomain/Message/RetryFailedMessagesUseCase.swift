import NyxFoundation
import os

/// Replays the whole outbox: every message left in `FAILED`, oldest first, and every group message
/// that reached somebody but still owes a copy to a member whose copy failed
/// (`docs/protocols/groups.md`, E4.3), which goes again to those members only.
///
/// Runs when the socket comes back authenticated. Ordering is the order the user wrote the
/// messages, so a conversation written during a dead connection arrives in the shape the sender
/// saw it.
///
/// ## Why the attempt budget lives here
/// A message can be undeliverable for good: a revoked DID, a peer that never comes back. Without a
/// budget every reconnect would push it at the socket again for the life of the install. The cap is
/// deliberately on the automatic sweep only: a user tapping retry goes straight to
/// `ResendMessageUseCase` and is always honoured.
///
/// The budget is only charged for a message that failed *on its own merits*. If the connection
/// drops mid-pass, every message left in the queue would have failed for that one reason, so the
/// pass stops and nobody is charged; otherwise a single outage could exhaust the entire outbox's
/// budget in one go and permanently strand messages that were never actually undeliverable. A
/// sweep cancelled mid-send charges nobody either, because that is how a drop usually reaches it:
/// the caller cancels the sweep as soon as `isConnected` goes false.
///
/// A replay that hands an attachment message to a transfer job
/// (`ResendMessageUseCase.Outcome.inTransfer`) has not sent it yet: the job can still fail it for
/// good, as when the mediator has no `blob/1` or its source is gone, and it is back in the outbox.
/// So its charge stands, also while the job still holds it `SENDING`, until it is sent or deleted.
///
/// ## Attachment messages (`docs/protocols/attachments.md`, "Lifetimes")
/// Each failed message is first asked what its replay needs
/// (`AttachmentTransferRepository.replayOf`):
/// - a text, or an attachment message whose items are all uploaded within their window, is
///   replayed as it always was: its descriptor goes with the outbox, and no job is needed;
/// - one with an item still to prepare or upload needs a transfer job, which can be scheduled only
///   while the app is visible. In the background it is left as it is, counted as
///   `Result.deferred` and not charged; `replayDeferredUntilCancelled` replays it once the app is
///   visible again;
/// - one past its window stays `FAILED`, its items expired before sending, counted as
///   `Result.expired` and not charged. The outbox never sends it again: only the user's Resend
///   does, as a new message.
///
/// ## Why the app holds one
/// A flapping connection can ask for a sweep several times in a few seconds. A second request while
/// a sweep is running is a no-op rather than a second pass over the same messages: a queued
/// duplicate sweep has nothing left to do by the time its turn comes. The budget is shared for the
/// same reason. A replay of what was deferred and a sweep take turns on one lock, so neither drops
/// the other.
public final class RetryFailedMessagesUseCase: Sendable {
  /// Automatic replays a single message gets per process before the sweep leaves it alone.
  public static let maxAttemptsPerMessage = 5

  /// How long a row may sit in `SENDING` before the sweep decides nobody is sending it.
  ///
  /// Generous on purpose: a slow pack plus a slow socket is normal, and the in-flight guard in the
  /// repository already covers sends this process is actually running. This bound is for rows
  /// abandoned by a process death, where nothing is coming to settle them.
  public static let staleSendingTimeoutMs: Int64 = 60_000

  /// What one sweep did.
  public struct Result: Sendable, Hashable {
    /// Messages that still had budget left and were pushed at the socket.
    public var attempted: Int
    /// How many of those reached `SENT`, or, for a group message that had reached somebody,
    /// reached every member it still owed a copy to.
    public var resent: Int
    /// Messages passed over because they had spent their budget.
    public var skipped: Int
    /// Rows found stranded in `SENDING` and settled back to `FAILED`.
    public var recovered: Int
    /// How many of the attempted were handed to a transfer job, not sent yet.
    public var inTransfer: Int
    /// Attachment messages that need a transfer job, left for the app to be visible.
    public var deferred: Int
    /// Attachment messages past their replay window, left `FAILED` for a Resend.
    public var expired: Int

    public init(
      attempted: Int,
      resent: Int,
      skipped: Int,
      recovered: Int = 0,
      inTransfer: Int = 0,
      deferred: Int = 0,
      expired: Int = 0
    ) {
      self.attempted = attempted
      self.resent = resent
      self.skipped = skipped
      self.recovered = recovered
      self.inTransfer = inTransfer
      self.deferred = deferred
      self.expired = expired
    }
  }

  /// What the sweeps remember between passes, by message id.
  private struct Ledgers: Sendable {
    /// The automatic replays already spent on each message in this process.
    var attempts: [CodeUnitKey: Int] = [:]
    /// Messages whose last automatic replay handed them to a transfer job: their charge stands
    /// while they are still `SENDING`.
    var handedToTransfer: Set<CodeUnitKey> = []
    /// Messages the last pass left for the app to be visible, because their replay needs a
    /// transfer job.
    var deferred: Set<CodeUnitKey> = []
  }

  private let messageRepository: any MessageRepository
  private let resendMessageUseCase: ResendMessageUseCase
  private let webSocketRepository: any WebSocketRepository
  private let transfers: any AttachmentTransferRepository
  private let visibility: any AppVisibility
  private let isolated: any IsolatedMailboxes
  private let clock: any NyxClock
  private let log: NyxLog

  /// One pass over the outbox at a time, a sweep or a replay of what was deferred.
  private let sweepLock = AsyncLock()

  /// Whether no sweep has run in this process yet. The first one settles a `sending` row whatever
  /// its age: nothing in a fresh process is sending one, and a message held offline by the process
  /// before it (its hold lived in memory) would otherwise wait for `staleSendingTimeoutMs`.
  private let firstSweep = OSAllocatedUnfairLock(initialState: true)
  /// The mailboxes that had a pass of their own.
  private let sweptMailboxes = OSAllocatedUnfairLock(initialState: Set<CodeUnitKey>())

  /// A sweep is running or waiting for its turn: another request for one is a no-op.
  private let sweepRequested = OSAllocatedUnfairLock(initialState: false)

  private let ledgers = OSAllocatedUnfairLock(initialState: Ledgers())

  public convenience init(
    messageRepository: any MessageRepository,
    resendMessageUseCase: ResendMessageUseCase,
    webSocketRepository: any WebSocketRepository,
    transfers: any AttachmentTransferRepository,
    visibility: any AppVisibility,
    isolated: any IsolatedMailboxes
  ) {
    self.init(
      messageRepository: messageRepository,
      resendMessageUseCase: resendMessageUseCase,
      webSocketRepository: webSocketRepository,
      transfers: transfers,
      visibility: visibility,
      isolated: isolated,
      clock: SystemClock(),
      log: NyxLog(.chat))
  }

  init(
    messageRepository: any MessageRepository,
    resendMessageUseCase: ResendMessageUseCase,
    webSocketRepository: any WebSocketRepository,
    transfers: any AttachmentTransferRepository,
    visibility: any AppVisibility,
    isolated: any IsolatedMailboxes = NoIsolatedMailboxes(),
    clock: any NyxClock,
    log: NyxLog
  ) {
    self.messageRepository = messageRepository
    self.resendMessageUseCase = resendMessageUseCase
    self.webSocketRepository = webSocketRepository
    self.transfers = transfers
    self.visibility = visibility
    self.isolated = isolated
    self.clock = clock
    self.log = log
  }

  /// Whether the sweep would still try `messageId`, rather than pass over it.
  public func hasBudgetLeft(_ messageId: String) -> Bool {
    ledgers.withLock { ($0.attempts[CodeUnitKey(messageId)] ?? 0) < Self.maxAttemptsPerMessage }
  }

  /// One sweep of the outbox, or nothing when a sweep is running or waiting for its turn already.
  ///
  /// - Throws: `CancellationError` only.
  public func callAsFunction() async throws -> Result {
    let requested = sweepRequested.withLock { requested in
      defer { requested = true }
      return !requested
    }
    guard requested else {
      log.debug("Outbox sweep already in flight - skipping this request")
      return Result(attempted: 0, resent: 0, skipped: 0)
    }
    defer { sweepRequested.withLock { $0 = false } }
    return try await sweepLock.withLock {
      let staleAfterMs = firstSweep.withLock { first in
        defer { first = false }
        return first ? 0 : Self.staleSendingTimeoutMs
      }
      return try await guarded { try await sweep(onlyDeferred: false, staleAfterMs: staleAfterMs) }
    }
  }

  /// Replays what is in the outbox of the chat of the mailbox `did`, whose link has just come up:
  /// a sweep leaves the chats with an isolated mailbox alone (`IsolatedMailboxes`). The first pass
  /// of a mailbox in this process settles its chat's rows whatever their age, as the first sweep
  /// does: a row a dead process left is sent by the same pass.
  ///
  /// - Throws: `CancellationError` only.
  public func fromMailbox(_ did: String) async throws {
    _ = try await sweepLock.withLock {
      let first = sweptMailboxes.withLock { $0.insert(CodeUnitKey(did)).inserted }
      let staleAfterMs = first ? 0 : Self.staleSendingTimeoutMs
      return try await guarded {
        try await sweep(onlyDeferred: false, mailbox: did, staleAfterMs: staleAfterMs)
      }
    }
  }

  /// Replays what a pass left for the app to be visible (`Result.deferred`) each time the app
  /// becomes visible, until cancelled: the WebSocket's start-up runs it beside each connection's
  /// sweep. A replay that finds nothing deferred reads nothing; one that comes while a sweep runs
  /// waits for it.
  ///
  /// - Throws: `CancellationError` once cancelled.
  public func replayDeferredUntilCancelled() async throws {
    for await _ in visibility.starts {
      if ledgers.withLock({ $0.deferred.isEmpty }) { continue }
      _ = try await sweepLock.withLock {
        try await guarded { try await sweep(onlyDeferred: true) }
      }
    }
    try Task.checkCancellation()
  }

  /// Releases the sends held for an update each time the mediator stops asking for one, until
  /// cancelled: the WebSocket's start-up runs it beside each connection's sweep. A send made while
  /// the mediator refuses this build stays `sending` (`MessageRepository.failStaleSendingMessages`
  /// leaves it alone), and nothing else would move it before a later reconnect's sweep, which
  /// settles only rows older than `staleSendingTimeoutMs`. When `WebSocketRepository.updateRequired`
  /// goes from set to nil on this connection, a pass settles every `sending` row nothing is
  /// sending, whatever its age, and replays the outbox, one pass at a time with the sweeps.
  ///
  /// - Throws: `CancellationError` once cancelled.
  public func releaseHeldUntilCancelled() async throws {
    var held = false
    for await required in webSocketRepository.observeUpdateRequired() {
      if required != nil {
        held = true
        continue
      }
      if !held { continue }
      held = false
      log.debug("The mediator takes this build again - releasing the held sends")
      _ = try await sweepLock.withLock {
        try await guarded { try await sweep(onlyDeferred: false, staleAfterMs: 0) }
      }
    }
    try Task.checkCancellation()
  }

  /// Runs `block`, swallowing a failure other than a cancellation: a broken outbox must not break
  /// reconnection.
  private func guarded(_ block: () async throws -> Result) async throws -> Result {
    do {
      return try await block()
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.warning("Outbox sweep failed: \(errorTypeName(error))")
      return Result(attempted: 0, resent: 0, skipped: 0)
    }
  }

  /// Those of `messages` a pass may send: with `mailbox`, the ones of its chat; without, the ones
  /// of the chats that have no isolated mailbox.
  private func sendable(_ messages: [Message], mailbox: String?) async throws -> [Message] {
    var dids: [CodeUnitKey: String?] = [:]
    var result: [Message] = []
    for message in messages {
      let key = CodeUnitKey(message.conversationId)
      if dids[key] == nil {
        dids[key] = .some(
          try await isolated.isolatedDid(ofConversation: message.conversationId))
      }
      if dids[key] == .some(mailbox) { result.append(message) }
    }
    return result
  }

  /// One pass over the outbox; with `onlyDeferred`, over the messages the last pass left for the
  /// app to be visible, and with `mailbox` over the chat of that mailbox. A row counts as stranded
  /// in `sending` once it is `staleAfterMs` old.
  private func sweep(
    onlyDeferred: Bool, mailbox: String? = nil,
    staleAfterMs: Int64 = RetryFailedMessagesUseCase.staleSendingTimeoutMs
  ) async throws -> Result {
    // First, rows nothing is going to settle. They are not FAILED, so the outbox cannot see them,
    // and they show a spinner in the chat forever. Done before the read below so they join this
    // pass rather than waiting for the next reconnect. Guarded separately: a reconcile that cannot
    // run is a reason to log, not a reason to leave every genuinely failed message sitting in the
    // outbox for another reconnect.
    var recovered = 0
    if !onlyDeferred {
      do {
        // A mailbox's pass settles its own chat's, and a sweep those of no mailbox: what waits
        // for a mailbox is not stranded by the main account's connect
        recovered = try await messageRepository.failStaleSendingMessages(
          olderThan: clock.currentTimeMillis - staleAfterMs
        ) { [isolated] conversationId in
          try await isolated.isolatedDid(ofConversation: conversationId) == mailbox
        }
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        log.warning("Could not reconcile rows stranded in SENDING: \(errorTypeName(error))")
      }
    }

    let failed = try await messageRepository.getFailedMessages()
    let failedIds = Set(failed.map { CodeUnitKey($0.id) })
    // The messages written offline wait in `sending` for this connection and are replayed from
    // there, beside the failed ones in the order they were written: they never read `failed`
    let held = try await messageRepository.heldOfflineMessages()
    let heldIds = Set(held.map { CodeUnitKey($0.id) })

    // A message a transfer job still holds keeps its charge; one back in the outbox keeps it as a
    // failed one, and one sent or deleted since lets it go.
    for messageId in ledgers.withLock({ Array($0.handedToTransfer) }) {
      let release: Bool
      if failedIds.contains(messageId) {
        release = true
      } else {
        release =
          try await messageRepository.getMessage(messageId: messageId.text)?.status
          != .sending
      }
      if release { _ = ledgers.withLock { $0.handedToTransfer.remove(messageId) } }
    }

    // Anything no longer failing, sent since or deleted with its conversation, drops out of the
    // ledger, so it neither grows forever nor punishes a message that recovers and fails again
    // much later.
    let outbox = (failed + held).enumerated()
      .sorted { ($0.element.timestamp, $0.offset) < ($1.element.timestamp, $1.offset) }
      .map(\.element)
    var replaying = ledgers.withLock { ledgers in
      let kept = failedIds.union(ledgers.handedToTransfer)
      ledgers.attempts = ledgers.attempts.filter { kept.contains($0.key) }
      ledgers.deferred.formIntersection(failedIds.union(heldIds))
      let deferred = ledgers.deferred
      return onlyDeferred ? outbox.filter { deferred.contains(CodeUnitKey($0.id)) } : outbox
    }
    replaying = try await sendable(replaying, mailbox: mailbox)

    if replaying.isEmpty {
      return Result(attempted: 0, resent: 0, skipped: 0, recovered: recovered)
    }

    var attempted = 0
    var resent = 0
    var skipped = 0
    var inTransfer = 0
    var deferring = 0
    var expired = 0

    var tried = Set<CodeUnitKey>()
    // A conversation whose replay failed sends nothing more in this pass: a later message of it
    // that went out would reach the recipient ahead of the one written before it. The failed one
    // and those behind it go in a later pass, in order; once it has spent its budget it is passed
    // over and holds nobody back.
    var stalled = Set<CodeUnitKey>()
    pass: while true {
      for message in replaying {
        let key = CodeUnitKey(message.id)
        tried.insert(key)
        let spent = ledgers.withLock { $0.attempts[key] ?? 0 }
        if spent >= Self.maxAttemptsPerMessage {
          skipped += 1
          continue
        }
        if stalled.contains(CodeUnitKey(message.conversationId)) {
          // A held one settles failed: left held, it would hold every new message of its chat
          if message.status == .sending {
            try await messageRepository.failHeld(messageId: message.id)
          }
          continue
        }

        switch try await transfers.replayOf(messageId: message.id) {
        case .send:
          break
        case .transfer:
          if !visibility.isVisible() {
            // A transfer job can be scheduled only while the app is visible: left as it is,
            // uncharged, for the next time it is.
            _ = ledgers.withLock { $0.deferred.insert(key) }
            deferring += 1
            continue
          }
        case .expired:
          // Its blob is past its window: only the user's Resend sends it, as a new message.
          _ = ledgers.withLock { $0.deferred.remove(key) }
          expired += 1
          continue
        }
        ledgers.withLock { ledgers in
          ledgers.deferred.remove(key)
          ledgers.attempts[key] = spent + 1
        }

        attempted += 1
        let outcome: Swift.Result<ResendMessageUseCase.Outcome, any Error>
        do {
          outcome =
            message.status == .sending
            ? try await resendMessageUseCase.resendHeld(message.id)
            : try await resendMessageUseCase.replay(message.id)
        } catch {
          // The sweep is being torn down, most often because the connection dropped and the
          // WebSocket's start-up cancelled it. The send was interrupted, not refused, so the charge
          // is rolled back before the cancellation carries on.
          restoreBudget(key, spent: spent)
          throw error
        }
        switch outcome {
        case .success(.sent):
          resent += 1
          _ = ledgers.withLock { $0.attempts.removeValue(forKey: key) }
          continue
        case .success(.inTransfer):
          // Not sent yet: the charge stands until it is.
          inTransfer += 1
          _ = ledgers.withLock { $0.handedToTransfer.insert(key) }
          continue
        case .failure:
          // Still failed: not one that another send took first
          if (try? await messageRepository.getMessage(messageId: message.id))?.status == .failed {
            stalled.insert(CodeUnitKey(message.conversationId))
          }
        }

        // A mailbox's frames go on its own link, whatever the main socket does
        if mailbox == nil && !webSocketRepository.isConnected {
          // The connection went away underneath this pass. This message and every one after it
          // failed for that reason rather than their own, so the charge is rolled back and the rest
          // are left untouched for the next reconnect.
          restoreBudget(key, spent: spent)
          log.info("Outbox sweep stopped early - connection lost mid-pass")
          break pass
        }
      }

      // A message held after the first read of them, while the pass ran, is replayed in this pass
      // too: the sweep that follows its hold may be this one, or none
      if onlyDeferred { break }
      replaying = try await sendable(
        messageRepository.heldOfflineMessages().filter { !tried.contains(CodeUnitKey($0.id)) },
        mailbox: mailbox)
      if replaying.isEmpty { break }
    }

    // Counts only: conversation ids and message bodies are the metadata this app protects.
    log.info(
      "Outbox sweep: \(resent) of \(attempted) resent, \(inTransfer) handed to a transfer job, "
        + "\(deferring) left for the foreground, \(expired) past their window, "
        + "\(skipped) past the retry limit, \(recovered) recovered from SENDING")
    return Result(
      attempted: attempted,
      resent: resent,
      skipped: skipped,
      recovered: recovered,
      inTransfer: inTransfer,
      deferred: deferring,
      expired: expired)
  }

  private func restoreBudget(_ messageId: CodeUnitKey, spent: Int) {
    ledgers.withLock { ledgers in
      if spent == 0 {
        ledgers.attempts[messageId] = nil
      } else {
        ledgers.attempts[messageId] = spent
      }
    }
  }
}
