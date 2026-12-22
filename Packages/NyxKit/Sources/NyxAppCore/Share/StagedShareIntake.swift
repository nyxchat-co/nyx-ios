import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import NyxShareCore
import os

/// Takes what the share extension staged in the app group into the app: the second hop of "Share
/// to Nyx" on iOS (`docs/parity.md`, Share to Nyx).
///
/// The link the extension opens the app with says nothing, so the app looks for a staged share when
/// it comes to the foreground and when the PIN opens the session, and only while the session is
/// signed in: until then the batch stays in the app group's `.complete` directory, which nothing reads, and lapses
/// after `ShareInbox.timeToLive`. A batch is claimed once (`ShareInbox.claim()`). Its files are
/// copied into `PickedFiles` as `nyx-pick://` sources, which the rest of the flow, the picker of the
/// conversation, the chat's `onSharedIn` and the attach pipeline, treats as the pick of a picker.
/// What is offered to `PendingShareStore` is then the same `SharedContent` Android builds, a text
/// with a contact verification link in it left out.
///
/// The batch is removed only once the share is offered. A lock that lands while the copies are
/// made empties them, so the batch goes back to the inbox (`ShareInbox.release(_:)`) and the PIN
/// finds the share again.
///
/// No name, path or text reaches a log.
@MainActor
public final class StagedShareIntake {
  private let inbox: ShareInbox?
  private let files: PickedFiles
  private let pending: PendingShareStore
  private let isSignedIn: @MainActor @Sendable () -> Bool
  private let startCleanup: StartCleanup
  private let qrErrorProvider: any QrErrorProvider
  private let handoff: ShareHandoff
  private let log = NyxLog(.app)
  /// A claim runs at a time: a second call while one runs finds nothing to take anyway.
  private var claiming = false

  init(
    inbox: ShareInbox?, files: PickedFiles, pending: PendingShareStore,
    isSignedIn: @escaping @MainActor @Sendable () -> Bool, startCleanup: StartCleanup,
    qrErrorProvider: any QrErrorProvider, handoff: ShareHandoff = ShareHandoff()
  ) {
    self.inbox = inbox
    self.files = files
    self.pending = pending
    self.isSignedIn = isSignedIn
    self.startCleanup = startCleanup
    self.qrErrorProvider = qrErrorProvider
    self.handoff = handoff
  }

  /// Takes the newest fresh staged share, if the session is signed in, and offers it for the
  /// user to place. Does nothing otherwise.
  public func claimIfNeeded() async {
    guard let inbox, !claiming else { return }
    // The extension's notification points at a share; once none is left to take it goes
    if !inbox.holdsFresh { handoff.withdraw() }
    guard isSignedIn() else { return }
    claiming = true
    defer { claiming = false }
    // The start's cleanup first, so it cannot empty the copies this makes
    await startCleanup.finished()
    guard isSignedIn() else { return }
    let files = files
    let taken = await Task.detached { Self.take(from: inbox, into: files) }.value
    guard let taken else {
      handoff.withdraw()
      return
    }
    // A lock that came while the copies were made has emptied them (`generation` moved on), and
    // the session's sign-in flag may still read true until its teardown ends
    if isSignedIn() && files.generation == taken.generation {
      inbox.finish(taken.staged)
      handoff.withdraw()
      if !taken.content.isEmpty {
        pending.offer(taken.content)
        if taken.failedCopies > 0 {
          qrErrorProvider.showQrError(.resource(.shareErrorSomeNotShared))
        }
      } else if taken.droppedLinkText || taken.failedCopies > 0 {
        qrErrorProvider.showQrError(.resource(.shareErrorCannotShare))
      }
    } else {
      for uri in taken.content.media + taken.content.documents { files.discard(uri) }
      // The batch goes back, so the share is still there after the PIN
      inbox.release(taken.staged)
    }
  }

  /// What `take(from:into:)` made of a batch: the batch, which stays claimed until the caller
  /// decides, the content built from its copies and the `PickedFiles` generation they were kept in.
  private struct Taken: Sendable {
    let staged: StagedShare
    let content: SharedContent
    let generation: Int
    let droppedLinkText: Bool
    /// How many files of the batch could not be copied.
    let failedCopies: Int
  }

  /// Claims the batch and keeps a copy of each file as a pick. The batch is not removed: copying
  /// leaves it whole, and on an APFS volume the copy shares the file's blocks.
  nonisolated private static func take(from inbox: ShareInbox, into files: PickedFiles) -> Taken? {
    guard let staged = inbox.claim() else { return nil }
    let generation = files.generation
    // A verification link verifies only from the outside channel it was sent over: one passed on
    // through Nyx would say nothing about who sent it, so a text that holds one is not taken
    let droppedLinkText = staged.text.map(VerifyLinkCodec.appearsIn) ?? false
    var content = SharedContent(text: droppedLinkText ? nil : staged.text)
    var failedCopies = 0
    for item in staged.items {
      guard
        let copy = try? files.copyForStaging(item.file, pathExtension: item.file.pathExtension),
        let uri = files.keep(
          movingFrom: copy, generation: generation, displayName: item.name,
          mediaType: item.mediaType)
      else {
        failedCopies += 1
        continue
      }
      switch item.route {
      case .media: content.media.append(uri)
      case .document: content.documents.append(uri)
      }
    }
    return Taken(
      staged: staged, content: content, generation: generation, droppedLinkText: droppedLinkText,
      failedCopies: failedCopies)
  }
}

/// The start's cleanup of leftovers, which a claim waits for: the process start sets the task, and
/// a claim before it ends waits for it.
final class StartCleanup: Sendable {
  private let task = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

  func set(_ task: Task<Void, Never>) {
    self.task.withLock { $0 = task }
  }

  /// Returns once the cleanup has run, at once when none was started.
  func finished() async {
    let task = task.withLock { $0 }
    await task?.value
  }
}

/// The app lock drops a share that waits for a conversation, as it deletes the copies it holds.
struct PendingShareLockCleanup: AppLockCleanup {
  let store: PendingShareStore

  @MainActor func onLocked() throws {
    store.cancel()
  }
}
