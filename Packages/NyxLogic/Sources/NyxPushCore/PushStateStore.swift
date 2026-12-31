import Darwin
import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n

/// Keeps the push state (`docs/protocols/push.md`) in the app group, where the app and the
/// notification service extension both read and write it: the port of nyx-android's
/// `PushStateStore`.
///
/// The state is the JSON file `push/state` under the given directory, in the app group
/// `Library/Application Support` for the app and the extension. It holds no key material: the
/// device push keys are Keychain items (`PushKeyKeychain`), so the file is not sealed, where
/// Android seals its file under a Keystore key. It is written with
/// `completeUntilFirstUserAuthentication` protection, so the extension reads it while the device
/// is locked once it has been unlocked after boot, as it reads the push keys, and the `push`
/// directory is excluded from backups, so a restored or transferred install starts at the
/// defaults. Reading it needs no PIN and no Navia or database key, so a push entry point can read
/// it before any key is open.
///
/// Two processes share the file, so nothing is cached: every read reads the file, where Android's
/// store, which one process owns, keeps the state in memory. An update reads, transforms and
/// writes under an exclusive `flock` on `push/state.lock`, so a write of the other process is never
/// lost; the lock is held for the read and the write only, never while the process could be
/// suspended. A file that is there but does not decode stands for `PushState.unreadable`, and is
/// replaced by the next write. A file that cannot be read at all reads as `unreadable` too, but an
/// update then throws and leaves it as it is, since it may be readable again later.
///
/// Every call blocks on the file, so callers make them off the main thread. Constructing this
/// value touches nothing. Safe from any thread.
public struct PushStateStore: Sendable {
  /// How long an update waits for the other process to release the lock before it throws.
  public static let defaultLockWait: Duration = .seconds(2)

  private static let pushDirectory = "push"
  private static let stateFile = "state"
  private static let lockFile = "state.lock"

  private static let log = NyxLog(.push)

  /// The `push` directory.
  public let directory: URL
  private let lockWait: Duration

  /// A store under `baseDirectory`: the state is `baseDirectory/push/state`.
  public init(baseDirectory: URL, lockWait: Duration = PushStateStore.defaultLockWait) {
    self.directory = baseDirectory.appending(path: Self.pushDirectory, directoryHint: .isDirectory)
    self.lockWait = lockWait
  }

  /// The store of the app and the extension, under the app group's `Library/Application
  /// Support`, or nil when the process has no app group container.
  public static func appGroup() -> PushStateStore? {
    guard
      let container = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: Localizer.appGroup)
    else { return nil }
    return PushStateStore(
      baseDirectory: container.appending(
        path: "Library/Application Support", directoryHint: .isDirectory)
    )
  }

  /// The mark that this install replaced its token before its first registration (`PushTokens`).
  public var installMarkerURL: URL { directory.appending(path: "install_marker") }

  private var stateURL: URL { directory.appending(path: Self.stateFile) }
  private var lockURL: URL { directory.appending(path: Self.lockFile) }

  /// The current state. Never throws.
  public func read() -> PushState {
    switch load() {
    case .state(let state): state
    case .unreadable: .unreadable
    }
  }

  /// Writes what `transform` makes of the current state, when it changes it, and returns the
  /// result.
  ///
  /// - Throws: `PushStateStoreError` when the state could not be read from or written to its
  ///   file; the state stays as it was.
  @discardableResult
  public func update(_ transform: (PushState) -> PushState) throws -> PushState {
    try withLock {
      let current: PushState
      switch load() {
      case .state(let state): current = state
      case .unreadable(let replaceable):
        guard replaceable else { throw PushStateStoreError.unreadable }
        current = .unreadable
      }
      let next = transform(current)
      if next != current { try save(next) }
      return next
    }
  }

  /// Deletes the state, so the next read starts at the defaults. The lock file stays, since a
  /// process may be waiting on it.
  ///
  /// - Throws: `PushStateStoreError` when the state is still there.
  public func clear() throws {
    guard FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) else {
      return
    }
    try withLock {
      do {
        try FileManager.default.removeItem(at: stateURL)
      } catch CocoaError.fileNoSuchFile {
        // Nothing to delete.
      } catch {
        throw PushStateStoreError.notDeleted
      }
    }
  }

  // MARK: - The file

  private enum Loaded {
    case state(PushState)
    /// The file does not decode (`replaceable`), or cannot be read at all.
    case unreadable(replaceable: Bool)
  }

  private func load() -> Loaded {
    let data: Data
    do {
      data = try Data(contentsOf: stateURL)
    } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
      return .state(PushState())
    } catch {
      // The type only: the state holds the token.
      Self.log.warning("Push state unreadable (file); it reads as unregistered")
      return .unreadable(replaceable: false)
    }
    guard let stored = try? JSONDecoder().decode(StoredPushState.self, from: data) else {
      Self.log.warning(
        "Push state unreadable (contents); it reads as unregistered until the next write")
      return .unreadable(replaceable: true)
    }
    return .state(stored.state)
  }

  private func save(_ state: PushState) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data: Data
    do {
      data = try encoder.encode(StoredPushState(state))
    } catch {
      throw PushStateStoreError.notWritten
    }
    do {
      try data.write(
        to: stateURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    } catch {
      throw PushStateStoreError.notWritten
    }
  }

  /// Creates the `push` directory, excluded from backups, when it is not there yet: for the state
  /// and for the app's install marker beside it (`PushTokens`).
  ///
  /// - Throws: `PushStateStoreError.directoryNotCreated`.
  public func makeDirectory() throws {
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try directory.excludeFromBackup()
    } catch {
      throw PushStateStoreError.directoryNotCreated
    }
  }

  /// Runs `body` holding the exclusive lock on `push/state.lock`, which every store of this
  /// directory takes, in this process and the other.
  private func withLock<T>(_ body: () throws -> T) throws -> T {
    try makeDirectory()
    let descriptor = lockURL.withUnsafeFileSystemRepresentation { path -> Int32 in
      guard let path else { return -1 }
      return Darwin.open(path, O_RDWR | O_CREAT | O_CLOEXEC, S_IRUSR | S_IWUSR)
    }
    guard descriptor >= 0 else { throw PushStateStoreError.lockUnavailable }
    // Closing the descriptor releases the lock.
    defer { _ = Darwin.close(descriptor) }
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: lockWait)
    while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
      guard errno == EWOULDBLOCK || errno == EINTR, clock.now < deadline else {
        throw PushStateStoreError.lockUnavailable
      }
      usleep(5_000)
    }
    return try body()
  }
}

/// Why `PushStateStore` could not read or write the state. Its text names the case only.
public enum PushStateStoreError: Error, Sendable, Hashable, CustomStringConvertible {
  /// The `push` directory could not be created.
  case directoryNotCreated
  /// The lock could not be opened, or the other process held it past the store's lock wait.
  case lockUnavailable
  /// The state file is there but could not be read, so an update would lose it.
  case unreadable
  /// The state could not be written.
  case notWritten
  /// The state could not be deleted.
  case notDeleted

  public var description: String {
    switch self {
    case .directoryNotCreated: "Push state directory not created"
    case .lockUnavailable: "Push state lock unavailable"
    case .unreadable: "Push state file unreadable"
    case .notWritten: "Push state not written"
    case .notDeleted: "Push state not deleted"
    }
  }
}

/// The JSON of the state file, under Android's field names, with `apns_contacted` for Android's
/// `firebase_contacted` and `kinds_shown` for iOS. Every
/// field Android reads with `get…` is required, so a file without one reads as unreadable; a wake
/// type, a slot or a kind this app does not know is dropped, as Android drops it.
private struct StoredPushState: Codable {
  var token: String?
  var apnsContacted: Bool
  var pendingRegister: Bool
  var registerRequests: Int32
  var pendingUnregister: Bool
  var registeredDay: Int64?
  var registeredWakes: [String]
  var currentKey: String?
  /// Empty when the mediator holds none.
  var voip: VoipRegistration?
  var pendingLogoutCleanUp: Bool
  var kindsShown: [String]
  var quietUntil: Int64?
  var soleChat: String?
  var cancelledRings: [RingMark]?
  var finishedRings: [RingMark]?
  var dismissHeld: Bool?

  enum CodingKeys: String, CodingKey {
    case token
    case apnsContacted = "apns_contacted"
    case pendingRegister = "pending_register"
    case registerRequests = "register_requests"
    case pendingUnregister = "pending_unregister"
    case registeredDay = "registered_day"
    case registeredWakes = "registered_wakes"
    case currentKey = "current_key"
    case voip
    case pendingLogoutCleanUp = "pending_logout_clean_up"
    case kindsShown = "kinds_shown"
    case quietUntil = "quiet_until"
    case soleChat = "sole_chat"
    case cancelledRings = "cancelled_rings"
    case finishedRings = "finished_rings"
    case dismissHeld = "dismiss_held"
  }

  init(_ state: PushState) {
    token = state.token
    apnsContacted = state.apnsContacted
    pendingRegister = state.pendingRegister
    registerRequests = state.registerRequests
    pendingUnregister = state.pendingUnregister
    registeredDay = state.registeredDay
    registeredWakes = state.registeredWakes.map(\.wire).sorted()
    currentKey = state.currentKey?.wire
    voip = state.voip ?? VoipRegistration()
    pendingLogoutCleanUp = state.pendingLogoutCleanUp
    kindsShown = NotificationKind.allCases.filter(state.kindsShown.contains).map(\.rawValue)
    quietUntil = state.quietUntilMs
    soleChat = state.soleChat
    cancelledRings = state.cancelledRings
    finishedRings = state.finishedRings
    dismissHeld = state.dismissHeld
  }

  /// With no record of it, a token that was registered may have one: under the current key, or with
  /// no key.
  private var voipState: VoipRegistration? {
    guard let voip else {
      if let key = DevicePushKeySlot.fromWire(currentKey) {
        return VoipRegistration(key: key, day: registeredDay)
      }
      return token == nil ? nil : VoipRegistration(day: 0)
    }
    return voip == VoipRegistration() ? nil : voip
  }

  var state: PushState {
    PushState(
      token: token,
      apnsContacted: apnsContacted,
      pendingRegister: pendingRegister,
      registerRequests: registerRequests,
      pendingUnregister: pendingUnregister,
      registeredDay: registeredDay,
      registeredWakes: Set(registeredWakes.compactMap(PushWakeType.fromWire)),
      currentKey: DevicePushKeySlot.fromWire(currentKey),
      voip: voipState,
      pendingLogoutCleanUp: pendingLogoutCleanUp,
      kindsShown: Set(
        kindsShown.compactMap { name in
          NotificationKind.allCases.first { Array($0.rawValue.utf8) == Array(name.utf8) }
        }
      ),
      quietUntilMs: quietUntil ?? 0,
      soleChat: soleChat,
      cancelledRings: cancelledRings ?? [],
      finishedRings: finishedRings ?? [],
      dismissHeld: dismissHeld ?? false
    )
  }
}
