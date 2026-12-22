import NyxDomain
import NyxPersistence
import os

/// A step of the transfer pipeline, and of the notification that goes with it. The raw
/// value is the Kotlin name.
public enum TransferPhase: String, Sendable, Hashable, CaseIterable {
  /// Reading the source and encrypting it into its file: "Preparing attachment".
  case prepare = "PREPARE"

  /// Asking for grants, uploading, and sending the descriptor: "Sending attachment".
  case upload = "UPLOAD"

  /// Downloading the received items the user tapped: "Downloading attachment".
  case download = "DOWNLOAD"
}

/// Why an item, and with it its message, failed for good (`docs/protocols/attachments.md`, "On the
/// device"). The raw value is the Kotlin name.
public enum SendFailure: String, Sendable, Hashable, CaseIterable {
  /// The source's grant is gone, or so is the source: "Source no longer available".
  case sourceGone = "SOURCE_GONE"

  /// Over 100 MiB padded (`too_large`, or the app's own check first): "This file is too large
  /// (max 100 MB)".
  case tooLarge = "TOO_LARGE"

  /// Reading or encrypting the source failed in a way another try cannot fix: "Couldn't prepare
  /// this item".
  case prepareFailed = "PREPARE_FAILED"

  /// A video over 15 minutes, refused before it is transcoded: "This video is too long (max
  /// 15 min)".
  case tooLong = "TOO_LONG"

  /// `blob/1` was missing on two connections in a row: "Attachments aren't available on this
  /// server yet."
  case attachmentsUnavailable = "ATTACHMENTS_UNAVAILABLE"

  /// `rate_limited` above 60 s, a daily limit: "Daily attachment limit reached", with Retry.
  case dailyLimit = "DAILY_LIMIT"

  /// The mediator refused the request (`invalid`, `forbidden`), or the request broke the
  /// attachments protocol.
  case refused = "REFUSED"

  /// The storage host refused the upload for good.
  case uploadRefused = "UPLOAD_REFUSED"

  /// The item's own ciphertext file is missing or damaged.
  case localFile = "LOCAL_FILE"

  /// A whistle thread's organisation does not take the item: its kind is not in the thread's
  /// `receive`, or its padded size is over the thread's `max_bytes`, or the thread says
  /// nothing of attachments any more.
  case notAccepted = "NOT_ACCEPTED"

  /// Transient failures, or failures nobody expected, ended the transfer runner's
  /// `MAX_STALLED_PASSES` passes in a row with nothing of the message stored further along.
  case retriesSpent = "RETRIES_SPENT"
}

/// What preparing one item came to.
public enum PrepareOutcome: Sendable, Hashable, CustomStringConvertible {
  /// Encrypted into its file: the item is the row as now stored, `ENCRYPTED`.
  case prepared(AttachmentRecord)

  /// For good, for the reason; nothing of it is left on disk.
  case failed(SendFailure)

  /// For now, such as a provider that failed to read: try again after `afterMs`.
  case retry(afterMs: Int64)

  /// The case and its reason or wait; the row's columns stay out, as `AttachmentRecord`'s own
  /// description leaves its secrets out.
  public var description: String {
    switch self {
    case .prepared: "Prepared"
    case .failed(let reason): "Failed(reason=\(reason.rawValue))"
    case .retry(let afterMs): "Retry(afterMs=\(afterMs))"
    }
  }
}

/// What uploading one item came to.
public enum UploadOutcome: Sendable, Hashable, CustomStringConvertible {
  /// The object is complete: the item is the row as now stored, `UPLOADED`.
  case uploaded(AttachmentRecord)

  /// For good, for `reason`. `retryAfterSeconds` is the `retry_after_s` of a `rate_limited` above
  /// 60 s, kept for the Retry hint.
  case failed(SendFailure, retryAfterSeconds: Int64? = nil)

  /// The step needs a connection newer than this one, or any connection at all; the job never
  /// dials.
  case waitForConnection

  /// For now: try again after `afterMs`, resuming from what is stored.
  case retry(afterMs: Int64)

  /// The item's row is gone, or no longer this upload's: its message was cancelled, deleted, or
  /// failed meanwhile.
  case gone

  /// The case and its reason or wait; the row's columns stay out.
  public var description: String {
    switch self {
    case .uploaded: "Uploaded"
    case .failed(let reason, let retryAfterSeconds):
      "Failed(reason=\(reason.rawValue), retryAfterSeconds="
        + (retryAfterSeconds.map(String.init) ?? "null") + ")"
    case .waitForConnection: "WaitForConnection"
    case .retry(let afterMs): "Retry(afterMs=\(afterMs))"
    case .gone: "Gone"
    }
  }
}

/// What downloading one received item came to (`docs/protocols/attachments.md`, "On the device").
public enum DownloadOutcome: Sendable, Hashable, CustomStringConvertible {
  /// The item ended in the state for good: `available` once verified, `expired` when the mediator
  /// no longer has the blob, `corrupt` when a check of the attachments protocol failed (its file is
  /// deleted), or the state of the same blob held on this device.
  case settled(TransferState)

  /// Refused for good by the mediator or the host: the item is `remote` again, for a tap to try
  /// once more.
  case stopped

  /// The grant needs a connection newer than this one, or any connection at all; nothing dials.
  case waitForConnection

  /// For now: try again after `afterMs`, resuming from what is stored.
  case retry(afterMs: Int64)

  /// The row is gone, or no longer `downloading`: its message was deleted, or another download
  /// settled it.
  case gone

  public var description: String {
    switch self {
    case .settled(let state): "Settled(state=\(state.rawValue))"
    case .stopped: "Stopped"
    case .waitForConnection: "WaitForConnection"
    case .retry(let afterMs): "Retry(afterMs=\(afterMs))"
    case .gone: "Gone"
    }
  }
}

/// The received items the user tapped to download in this process (`docs/protocols/attachments.md`,
/// "On the device", "Transfers the user started"): the download job's queue is the `downloading`
/// rows among them, and the automatic downloads leave them to it. The `attachments` table has no
/// column for it, so it lives as long as the process does; after a process death the automatic
/// downloads resume such an item in the foreground.
///
/// Ids are matched code unit for code unit, as Kotlin's `Set<String>` matches them.
public final class TappedDownloads: Sendable {
  private let items = OSAllocatedUnfairLock(initialState: Set<CodeUnitKey>())

  public init() {}

  public func add(_ itemId: String) {
    _ = items.withLock { $0.insert(CodeUnitKey(itemId)) }
  }

  public func remove(_ itemId: String) {
    _ = items.withLock { $0.remove(CodeUnitKey(itemId)) }
  }

  /// Kotlin's `itemId in tapped`.
  public func contains(_ itemId: String) -> Bool {
    items.withLock { $0.contains(CodeUnitKey(itemId)) }
  }
}

/// What one pass of the transfer runner came to.
public enum TransferPassResult: Sendable, Hashable {
  /// The session is not usable: nothing was read, nothing was touched.
  case noSession

  /// Nothing is left for the phases this pass ran.
  case done

  /// A grant or a descriptor needs a socket that is not there; the next connection or
  /// foregrounding resumes it.
  case waitForConnection

  /// A transient failure outlasted the retries of this pass; the job tries again after `afterMs`.
  case retry(afterMs: Int64)

  /// The app lock, or a cancel, stopped the pass; what is stored resumes it.
  case stopped
}

/// A message that failed for good, and why: its `reason`, and a daily limit's wait.
public struct TransferFailure: Sendable, Hashable {
  public let reason: SendFailure
  public let retryAfterSeconds: Int64?

  public init(reason: SendFailure, retryAfterSeconds: Int64?) {
    self.reason = reason
    self.retryAfterSeconds = retryAfterSeconds
  }
}

/// The reason each message of this process failed for good, so its Retry hint can say why (the
/// attachments protocol, "Failures": `retry_after_s` above 60 s is kept for it), and how many
/// passes in a row ended on each message still sending with nothing of it stored further along. The
/// `attachments` table has no column for either, so they live as long as the process does. The
/// reasons are observable (`recorded`), so a chat on screen shows a failure's line as it is
/// recorded.
///
/// Message ids are keyed code unit for code unit, as Kotlin's maps key them.
public final class TransferFailures: Sendable {
  private let failures = StateCell<[CodeUnitKey: TransferFailure]>([:])
  private let stalledPasses = OSAllocatedUnfairLock(initialState: [CodeUnitKey: Int]())

  public init() {}

  /// Every message that failed for good in this process, by message id, as it stands now.
  public var recorded: [String: TransferFailure] {
    Self.byId(failures.value)
  }

  /// `recorded`, then each change to it, until the reader is cancelled.
  public func observeRecorded() -> AsyncStream<[String: TransferFailure]> {
    let changes = failures.observe()
    return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let forwarding = Task {
        for await value in changes { continuation.yield(Self.byId(value)) }
        continuation.finish()
      }
      continuation.onTermination = { _ in forwarding.cancel() }
    }
  }

  public func record(_ messageId: String, _ failure: TransferFailure) {
    let key = CodeUnitKey(messageId)
    update { $0[key] = failure }
    _ = stalledPasses.withLock { $0.removeValue(forKey: key) }
  }

  public func of(_ messageId: String) -> TransferFailure? {
    failures.value[CodeUnitKey(messageId)]
  }

  /// Another pass ended on `messageId` with nothing stored further along; how many in a row now.
  public func stalled(_ messageId: String) -> Int {
    stalledPasses.withLock { stalled in
      let count = (stalled[CodeUnitKey(messageId)] ?? 0) + 1
      stalled[CodeUnitKey(messageId)] = count
      return count
    }
  }

  /// A pass stored `messageId` further along: its run of stalled passes starts again.
  public func progressed(_ messageId: String) {
    _ = stalledPasses.withLock { $0.removeValue(forKey: CodeUnitKey(messageId)) }
  }

  public func clear(_ messageId: String) {
    let key = CodeUnitKey(messageId)
    update { $0.removeValue(forKey: key) }
    _ = stalledPasses.withLock { $0.removeValue(forKey: key) }
  }

  /// `MutableStateFlow.update`: `transform` of the current map, set in one step.
  private func update(_ transform: (inout [CodeUnitKey: TransferFailure]) -> Void) {
    while true {
      let current = failures.value
      var next = current
      transform(&next)
      if failures.compareAndSet(expected: current, newValue: next) { return }
    }
  }

  private static func byId(_ failures: [CodeUnitKey: TransferFailure]) -> [String: TransferFailure]
  {
    Dictionary(failures.map { ($0.key.text, $0.value) }, uniquingKeysWith: { first, _ in first })
  }
}
