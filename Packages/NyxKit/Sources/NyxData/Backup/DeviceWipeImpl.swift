import Foundation
import NyxDomain
import NyxFoundation
import NyxSecurity

/// `DeviceWipe` on the app's private storage: the port of nyx-android's `DeviceWipeImpl`, which
/// erases the phone in the process that serves it. A restart follows on Android; here the caller
/// routes to Welcome and `resetState` has made every object that kept a copy of the old account
/// forget it.
///
/// In this order:
///  1. the stores close (`closeStores`: the database and Navia), a failure to close ignored;
///  2. every directory of `directories` is emptied and kept: the attachments, the temp files and
///     the exports among them; what `leftovers` names is removed whole;
///  3. the vault, the database and Navia's store go, and every Keychain service of the app is
///     emptied (`InstallReset.erase()`), then whatever else holds a key (`eraseKeys`, the push
///     device keys and the push state);
///  4. `resetState`, and then, only when every step before it succeeded, `onErased`: the state
///     that must outlive a failed erase, such as the flag of a phone whose account moved to
///     another one, which the screen that offers the retry reads.
///
/// The files go before the keys, so a process killed in between restarts with a vault and no
/// preferences, never with preferences that name a store already gone. Each step runs whatever
/// the one before did; the first failure of a step after the close is thrown at the end, so the
/// caller can offer a retry, which finds the rest already gone.
public final class DeviceWipeImpl: DeviceWipe {
  private let closeStores: @Sendable () async throws -> Void
  private let directories: @Sendable () -> [URL]
  private let leftovers: @Sendable () -> [URL]
  private let erase: @Sendable () throws -> Void
  private let resetState: @Sendable () -> Void
  private let onErased: @Sendable () -> Void
  // FileManager's methods are safe to call from any thread; Foundation does not mark it Sendable
  nonisolated(unsafe) private let fileManager: FileManager

  /// The wipe `installReset`, `directories` and `leftovers` describe: `closeStores` first, then each
  /// directory emptied and each leftover removed, then `installReset.erase()` and `eraseKeys`, then
  /// `resetState`, then `onErased` if nothing failed.
  public convenience init(
    closeStores: @escaping @Sendable () async throws -> Void,
    directories: @escaping @Sendable () -> [URL],
    leftovers: @escaping @Sendable () -> [URL] = { [] },
    installReset: InstallReset,
    eraseKeys: @escaping @Sendable () throws -> Void,
    resetState: @escaping @Sendable () -> Void,
    onErased: @escaping @Sendable () -> Void
  ) {
    self.init(
      closeStores: closeStores, directories: directories, leftovers: leftovers,
      erase: {
        var first: (any Error)?
        do { try installReset.erase() } catch { first = error }
        do { try eraseKeys() } catch { first = first ?? error }
        if let first { throw first }
      },
      resetState: resetState, onErased: onErased, fileManager: .default)
  }

  init(
    closeStores: @escaping @Sendable () async throws -> Void,
    directories: @escaping @Sendable () -> [URL],
    leftovers: @escaping @Sendable () -> [URL] = { [] },
    erase: @escaping @Sendable () throws -> Void,
    resetState: @escaping @Sendable () -> Void,
    onErased: @escaping @Sendable () -> Void,
    fileManager: FileManager
  ) {
    self.closeStores = closeStores
    self.directories = directories
    self.leftovers = leftovers
    self.erase = erase
    self.resetState = resetState
    self.onErased = onErased
    self.fileManager = fileManager
  }

  /// - Throws: the first failure of the file removal or the key erase; `CancellationError` is
  ///   never thrown, as the erase is not cut short.
  public func wipe() async throws {
    do {
      try await closeStores()
    } catch {
      // Closing is a courtesy, and impossible with the key gate closed: the files go either way.
      // Nothing is logged: this is also the erase of the presence check and of a duress PIN.
    }
    var failure: (any Error)?
    for directory in directories() {
      do {
        try empty(directory)
      } catch {
        failure = failure ?? error
      }
    }
    for item in leftovers() where fileManager.fileExists(atPath: item.path(percentEncoded: false)) {
      do {
        try fileManager.removeItem(at: item)
      } catch {
        failure = failure ?? error
      }
    }
    do {
      try erase()
    } catch {
      failure = failure ?? error
    }
    resetState()
    if let failure { throw failure }
    onErased()
  }

  /// Deletes what is inside `directory`, which stays. A directory that is not there is skipped.
  private func empty(_ directory: URL) throws {
    let items: [URL]
    do {
      items = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    } catch CocoaError.fileReadNoSuchFile {
      return
    }
    var failure: (any Error)?
    for item in items {
      do {
        try fileManager.removeItem(at: item)
      } catch {
        failure = failure ?? error
      }
    }
    if let failure { throw failure }
  }
}
