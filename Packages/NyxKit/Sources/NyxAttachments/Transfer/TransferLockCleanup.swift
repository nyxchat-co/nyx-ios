import NyxDomain
import NyxFoundation
import os

/// What the app lock and the transfer layer empty of the export directory, the copies of items
/// handed to another app: nyx-android's `ExportDirectory`, whose port `ExportDirectory`
/// conforms to it.
public protocol ExportDirectoryCleanup: Sendable {
  /// Deletes everything there and stops every timer, at once, on the caller's thread.
  func sweep()

  /// `sweep()`, off the caller's thread.
  func empty() async
}

/// What the app lock does to the players of voice notes and videos: nyx-android's
/// `AttachmentPlayers`, whose port `AttachmentPlayers` conforms to it.
public protocol AttachmentPlayersCleanup: Sendable {
  /// Pauses every player held, releases it and forgets it.
  @MainActor func releaseAll()
}

/// What the app lock does to the system player of a video's "Open with", which shows the
/// decrypted video over the app: `ExportLauncher`, in the app, conforms to it.
public protocol ExportPlayerCleanup: Sendable {
  /// Stops the player and takes it down without animation, if one is up, ending its hand-off.
  @MainActor func closeForLock()
}

/// What the app lock does to the decoded images held in memory: nyx-android's
/// `AttachmentMemoryCache`, whose port `AttachmentMemoryCache` conforms to it.
public protocol AttachmentImageCacheCleanup: Sendable {
  /// Empties the cache.
  @MainActor func clear()
}

/// Attachments' part of the app lock (`docs/protocols/attachments.md`, "On the device"): the port
/// of nyx-android's `data/attachments/transfer/TransferLockCleanup.kt`. At the lock deadline, in
/// the foreground or the background, every transfer and the preparation are cancelled (a chunk in
/// flight is aborted; what is stored resumes them after the PIN), the jobs are stopped, the
/// in-memory voice-draft keys are dropped, each draft's file with them
/// (`VoiceDrafts.discardAll()`), the players are paused and released, the image memory cache is
/// emptied, the system player of a video's "Open with" is taken down, the export directory is
/// emptied, so no other app reads a copy past the lock, a voice note being recorded is ended and
/// deleted (`VoiceRecorder.discardForLock()`), `tmp/` is emptied, and the lock's stale sweep is
/// armed for the next PIN (`TransferManager.cleanUpAfterLock()`).
///
/// Everything up to the recorder's discard runs in `onLocked()`, before the session closes; what
/// suspends, the recording's deletion and `tmp/`, runs in `finishAfterLock()`, alongside the close.
/// Each step of `onLocked()` runs whatever the ones before it came to: a part that cannot be built,
/// or a step that throws, is logged by its type, and `onLocked()` does not throw, so
/// `finishAfterLock()` still empties `tmp/`, as Android's `finally` empties it whatever the
/// recorder's discard came to. Android's parts are built by Dagger and do not fail; these are
/// factories that may throw.
///
/// A PIN or a logout that cancels the teardown while it waits for the discard leaves `tmp/` and
/// the sweep alone, as Android's `emptyTmp()` throws on a cancelled coroutine: the wait for the
/// discard is not cancellable, so the cancellation is checked once it ends.
public final class TransferLockCleanup: AppLockCleanup, Sendable {
  private let transferManager: @Sendable () throws -> TransferManager
  private let players: @Sendable () throws -> any AttachmentPlayersCleanup
  private let imageCache: @Sendable () throws -> any AttachmentImageCacheCleanup
  private let voiceDrafts: @Sendable () throws -> VoiceDrafts
  private let voiceRecorder: @Sendable () throws -> VoiceRecorder
  private let exportPlayer: @MainActor @Sendable () throws -> any ExportPlayerCleanup
  private let exports: @Sendable () throws -> any ExportDirectoryCleanup
  private let log = NyxLog(.attachments)

  /// The recorder's discard `onLocked()` started, for `finishAfterLock()` to wait for.
  private let discarding = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

  /// The cleanup over what it stops, each built when the lock first needs it.
  public init(
    transferManager: @escaping @Sendable () throws -> TransferManager,
    players: @escaping @Sendable () throws -> any AttachmentPlayersCleanup,
    imageCache: @escaping @Sendable () throws -> any AttachmentImageCacheCleanup,
    voiceDrafts: @escaping @Sendable () throws -> VoiceDrafts,
    voiceRecorder: @escaping @Sendable () throws -> VoiceRecorder,
    exportPlayer: @escaping @MainActor @Sendable () throws -> any ExportPlayerCleanup,
    exports: @escaping @Sendable () throws -> any ExportDirectoryCleanup
  ) {
    self.transferManager = transferManager
    self.players = players
    self.imageCache = imageCache
    self.voiceDrafts = voiceDrafts
    self.voiceRecorder = voiceRecorder
    self.exportPlayer = exportPlayer
    self.exports = exports
  }

  /// The part that cannot wait, before the session close; each step whatever the ones before it
  /// came to.
  @MainActor public func onLocked() {
    step("Transfers not stopped at the lock") { try self.transferManager().stopForLock() }
    step("Voice drafts not discarded at the lock") { try self.voiceDrafts().discardAll() }
    step("Players not released at the lock") { try self.players().releaseAll() }
    step("Image cache not cleared at the lock") { try self.imageCache().clear() }
    // Before the sweep: the player holds its copy open, and must not show over the lock screen
    step("Export player not closed at the lock") { try self.exportPlayer().closeForLock() }
    step("Exports not emptied at the lock") { try self.exports().sweep() }
    step("Voice note not discarded at the lock") {
      // Its microphone stops before this returns too, unless a start or a stop holds it
      let discard = try self.voiceRecorder().discardForLock()
      self.discarding.withLock { $0 = discard }
    }
  }

  /// Runs `body`, logging what it throws under `what`, by its type only.
  @MainActor private func step(_ what: String, _ body: () throws -> Void) {
    do {
      try body()
    } catch {
      log.error("\(what): \(errorTypeName(error))")
    }
  }

  /// The part that suspends, alongside the close: the recording's file goes, then `tmp/` and the
  /// next PIN's sweep, however the discard ended.
  ///
  /// - Throws: `CancellationError` when a PIN or a logout cancelled it, before `tmp/` is emptied.
  public func finishAfterLock() async throws {
    let discard = discarding.withLock { discarding in
      defer { discarding = nil }
      return discarding
    }
    await discard?.value
    // The wait above ignores a cancel; Kotlin's suspending discard would have thrown
    try Task.checkCancellation()
    try await transferManager().cleanUpAfterLock()
  }
}
