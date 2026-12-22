import Foundation
import NyxFoundation
import NyxPushCore

/// Every token operation of push, one at a time (`docs/protocols/push.md`, "What a
/// woken app does", the push protocol): the token a registration carries, with the install's token
/// reset before the first one, its replacement after a refusal, and its deletion: the port of
/// nyx-android's `PushTokens`. It is the one caller of `PushTokenClient`, and it records in the
/// push state the token each call leaves.
///
/// The install's token reset runs inside the first registration's token fetch, under the same
/// lock, and leaves an install marker, `install_marker` in the push state's `push` directory,
/// which is excluded from backups, so a restored or transferred install replaces its token before
/// it registers one. Nothing resets the token before the push registrar needs one, so while the
/// mediator lists no `push/1` the app registers nothing with APNs. APNs hands an install the same
/// token again more often than not, so the reset and the replacement after a refusal unregister
/// and register the install but may not change the token, where FCM always hands out a new one.
///
/// Every call can contact Apple, so callers check the privacy level's push first. Constructing this value touches nothing. Safe from any thread.
public final class PushTokens: Sendable {
  static let installMarker = "install_marker"

  private let client: any PushTokenClient
  private let store: PushStateStore
  private let lock = AsyncLock()

  public init(client: any PushTokenClient, store: PushStateStore) {
    self.client = client
    self.store = store
  }

  private var markerURL: URL { store.directory.appending(path: Self.installMarker) }

  /// The token a registration carries: the current one, fetched from APNs, and recorded. At the
  /// first registration since the app was installed or restored, the install is unregistered and
  /// registered again instead, and the install is marked once that went through; a failure
  /// leaves it unmarked, so the next registration tries again.
  ///
  /// - Throws: what the client and the push state throw; `CancellationError` when the calling
  ///   task is cancelled first.
  public func tokenForRegistration() async throws -> String {
    try await lock.withLock {
      if isMarked {
        let token = try await contacting { try await client.fetchToken() }
        try record(token)
        return token
      }
      let token = try await replaceLocked()
      try writeInstallMarker()
      return token
    }
  }

  /// Unregisters the install, fetches the token again and records it: the answer to a `forbidden`
  /// or `invalid` registration.
  ///
  /// - Throws: what the client and the push state throw.
  @discardableResult
  public func replaceToken() async throws -> String {
    try await lock.withLock { try await replaceLocked() }
  }

  /// Unregisters the install and records that no token is left, when it may hold one: a call
  /// that can register it was made (`PushState.apnsContacted`, Android's `firebaseContacted`),
  /// even one cancelled before APNs answered, a token is on record, or the system says the install
  /// is registered. Does nothing otherwise, so it never contacts Apple for an install that never
  /// registered.
  ///
  /// - Throws: what the client and the push state throw; the push state then still says there is
  ///   something to delete, and the next call tries again. `CancellationError` when the calling
  ///   task is cancelled while it waits for another token call to end.
  public func deleteAll() async throws {
    try await lock.withLock {
      let state = store.read()
      if !state.apnsContacted && state.token == nil {
        guard await client.isRegistered() else { return }
      }
      try await client.deleteToken()
      try store.update { state in
        var next = state
        next.token = nil
        next.apnsContacted = false
        return next
      }
    }
  }

  private var isMarked: Bool {
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(
      atPath: markerURL.path(percentEncoded: false), isDirectory: &isDirectory)
    return exists && !isDirectory.boolValue
  }

  private func replaceLocked() async throws -> String {
    let token = try await contacting {
      try await client.deleteToken()
      return try await client.fetchToken()
    }
    try record(token)
    return token
  }

  /// Runs `call`, which may register the install with APNs, once the push state records that it
  /// may (`PushState.apnsContacted`), as Android's `contacting` does: a fetch cancelled or failed
  /// after the system was asked to register is then still cleaned up by `deleteAll()`.
  private func contacting<T>(_ call: () async throws -> T) async throws -> T {
    try store.update { state in
      var next = state
      next.apnsContacted = true
      return next
    }
    return try await call()
  }

  /// Records `token`; a token other than the one on record owes the mediator a registration. While
  /// the registration is being withdrawn, a pending unregister stays as it is.
  private func record(_ token: String) throws {
    try store.update { state in
      if let current = state.token, Array(current.utf8) == Array(token.utf8) { return state }
      var next = state
      next.token = token
      return state.pendingUnregister ? next : next.requestingRegister()
    }
  }

  private func writeInstallMarker() throws {
    try store.makeDirectory()
    try Data().write(to: markerURL, options: [.completeFileProtectionUntilFirstUserAuthentication])
  }
}
