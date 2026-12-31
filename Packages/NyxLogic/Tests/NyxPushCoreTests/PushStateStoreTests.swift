import Darwin
import Foundation
import NyxDomain
import NyxLogicTestSupport
import Testing
import os

@testable import NyxPushCore

/// Pins the push state of `docs/protocols/push.md`: it lives in the `push` directory of the
/// app group, holds no key material, is kept out of backups, starts at the defaults (background
/// delivery on, nothing pending), keeps what was written across processes, and fails closed when it
/// cannot be read. The port of nyx-android's `PushStateStoreTest`; the iOS cases at the end pin
/// what two processes sharing the file need.
@Suite(.timeLimit(.minutes(1)))
final class PushStateStoreTests {
  private let folder = TemporaryFolder()
  private var base: URL { folder.url.appending(path: "Application Support") }
  private var stateURL: URL { base.appending(path: "push/state") }

  private func store(_ base: URL? = nil, lockWait: Duration = .seconds(2)) -> PushStateStore {
    PushStateStore(baseDirectory: base ?? self.base, lockWait: lockWait)
  }

  @Test("should start at the defaults")
  func defaults() {
    let state = store().read()

    #expect(state == PushState())
    #expect(!state.pendingRegister)
    #expect(!state.pendingUnregister)
    #expect(state.kindsShown.isEmpty)
  }

  @Test("should write nothing while it is only read")
  func readWritesNothing() {
    _ = store().read()

    #expect(!FileManager.default.fileExists(atPath: base.path(percentEncoded: false)))
  }

  @Test("should keep every field across processes")
  func keepsEveryField() throws {
    // Given
    let written = PushState(
      token: "apns-token",
      apnsContacted: true,
      pendingRegister: true,
      registerRequests: 3,
      pendingUnregister: false,
      registeredDay: 20_366,
      registeredWakes: [.message],
      currentKey: .b,
      pendingLogoutCleanUp: true,
      kindsShown: [.chat, .connection],
      quietUntilMs: 1_700_000_000_000,
      soleChat: "chat-1"
    )

    // When
    try store().update { _ in written }

    // Then - a store of a later process reads it all back
    #expect(store().read() == written)
  }

  @Test("should keep the state in one file, readable after the first unlock, out of backups")
  func oneFileOutOfBackups() throws {
    // When
    try store().update { state in
      var next = state
      next.token = "apns-token"
      next.currentKey = .a
      return next
    }

    // Then - the state and its lock, nothing else
    #expect(folder.files(under: base) == ["push/state", "push/state.lock"])
    let values = try base.appending(path: "push").resourceValues(forKeys: [.isExcludedFromBackupKey]
    )
    #expect(values.isExcludedFromBackup == true)
    let protection = try stateURL.resourceValues(forKeys: [.fileProtectionKey]).fileProtection
    #expect(protection == .completeUntilFirstUserAuthentication)
    // Android's fields, the kinds shown and the rings; a slot is named, never a key
    let json = try #require(
      try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as? [String: Any])
    #expect(
      Set(json.keys) == [
        "token", "apns_contacted", "pending_register", "register_requests",
        "pending_unregister",
        "registered_wakes", "current_key", "voip", "pending_logout_clean_up", "kinds_shown",
        "quiet_until", "cancelled_rings", "finished_rings", "dismiss_held",
      ])
    #expect(json["current_key"] as? String == "a")
  }

  @Test("should keep that a dismiss was asked for, and take a file without it for none")
  func dismissHeld() throws {
    #expect(!store().read().dismissHeld)

    try store().update { _ in PushState(dismissHeld: true) }

    #expect(store().read().dismissHeld)
  }

  @Test("should take a file without the ring registration for one under the current key")
  func fileWithoutVoip() throws {
    // Given - a registered install, and the same file without the record
    try store().update { _ in PushState(registeredDay: 20_366, currentKey: .b) }
    #expect(store().read().voip == nil)
    var json = try #require(
      try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as? [String: Any])
    json["voip"] = nil
    try JSONSerialization.data(withJSONObject: json).write(to: stateURL)

    // Then
    #expect(store().read().voip == VoipRegistration(key: .b, day: 20_366))
  }

  @Test("should hand back the state an update wrote")
  func handsBackTheUpdate() throws {
    let state = try store().update { state in
      var next = state
      next.pendingRegister = true
      return next
    }

    #expect(state.pendingRegister)
  }

  @Test("should read a restored install at the defaults")
  func restoredInstall() throws {
    // Given - the state of the handset the data came from
    try store(folder.url.appending(path: "first")).update { state in
      var next = state
      next.token = "old"
      return next
    }

    // Then - the push directory, excluded from backups, did not travel
    #expect(store(folder.url.appending(path: "restored")).read() == PushState())
  }

  @Test("should fail closed on a damaged file")
  func damagedFile() throws {
    // Given
    try FileManager.default.createDirectory(
      at: base.appending(path: "push"), withIntermediateDirectories: true)
    try Data(repeating: 7, count: 40).write(to: stateURL)

    // Then
    let state = store().read()
    #expect(state == PushState.unreadable)
    #expect(state.pendingUnregister)
    #expect(state.apnsContacted)
  }

  @Test("should replace an unreadable state with the next write")
  func replacesUnreadable() throws {
    // Given
    try FileManager.default.createDirectory(
      at: base.appending(path: "push"), withIntermediateDirectories: true)
    try Data(repeating: 7, count: 40).write(to: stateURL)

    // When - a registration is asked for again
    try store().update { $0.requestingRegister() }

    // Then
    let state = store().read()
    #expect(state.pendingRegister)
    #expect(!state.pendingUnregister)
  }

  @Test("should forget everything when cleared")
  func clears() throws {
    // Given
    try store().update { state in
      var next = state
      next.token = "apns-token"
      next.pendingRegister = true
      return next
    }

    // When
    try store().clear()

    // Then - the state is gone, the lock stays, and a later process starts at the defaults
    #expect(store().read() == PushState())
    #expect(folder.files(under: base) == ["push/state.lock"])
  }

  @Test("should count a new register request and clear a pending unregister")
  func requestingRegister() {
    let state = PushState(registerRequests: 4, pendingUnregister: true).requestingRegister()

    #expect(state.pendingRegister)
    #expect(!state.pendingUnregister)
    #expect(state.registerRequests == 5)
  }

  @Test("should keep the token out of its string form")
  func tokenOutOfText() {
    let state = PushState(token: "apns-token-secret")

    #expect(!String(describing: state).contains("apns-token-secret"))
    #expect(!String(reflecting: state).contains("apns-token-secret"))
    var dumped = ""
    dump(state, to: &dumped)
    #expect(!dumped.contains("apns-token-secret"))
  }

  // MARK: - iOS: two processes, one file

  @Test("should read what another store of the same directory wrote")
  func readsTheOtherProcess() throws {
    // Given - the extension's store has read the state
    let extensionStore = store()
    #expect(!extensionStore.read().pendingRegister)

    // When - the app's store writes
    try store().update { state in
      var next = state
      next.pendingRegister = true
      return next
    }

    // Then - nothing cached: the next read sees it, where Android's one process serves memory
    #expect(extensionStore.read().pendingRegister)
  }

  @Test("should lose no update when two stores update at once")
  func noLostUpdate() throws {
    let app = store()
    let pushExtension = store()
    let failures = Failures()

    DispatchQueue.concurrentPerform(iterations: 100) { index in
      do {
        try (index.isMultiple(of: 2) ? app : pushExtension).update { $0.requestingRegister() }
      } catch {
        failures.add()
      }
    }

    #expect(failures.count == 0)
    #expect(store().read().registerRequests == 100)
  }

  @Test("should throw and change nothing while the other process holds the lock")
  func lockHeld() throws {
    // Given - another process holds the lock
    try store().update { $0 }
    let descriptor = open(
      base.appending(path: "push/state.lock").path(percentEncoded: false), O_RDWR)
    #expect(descriptor >= 0)
    defer { close(descriptor) }
    #expect(flock(descriptor, LOCK_EX) == 0)

    // When / Then
    #expect(throws: PushStateStoreError.lockUnavailable) {
      try self.store(lockWait: .milliseconds(100)).update { $0.requestingRegister() }
    }
    #expect(!store().read().pendingRegister)

    // And - released, the update goes through
    #expect(flock(descriptor, LOCK_UN) == 0)
    #expect(try store().update { $0.requestingRegister() }.pendingRegister)
  }

  @Test("should throw rather than replace a state file it cannot read")
  func unreadableFileStays() throws {
    // Given - a state the process cannot read, as a file that is still protected would be
    try FileManager.default.createDirectory(at: stateURL, withIntermediateDirectories: true)

    // Then - it reads as off, and an update leaves it alone
    #expect(store().read() == PushState.unreadable)
    #expect(throws: PushStateStoreError.unreadable) {
      try self.store().update { $0.requestingRegister() }
    }
    var isDirectory: ObjCBool = false
    #expect(
      FileManager.default.fileExists(
        atPath: stateURL.path(percentEncoded: false), isDirectory: &isDirectory))
    #expect(isDirectory.boolValue)
  }

  @Test("should read a file without a field Android requires as unreadable")
  func missingField() throws {
    try FileManager.default.createDirectory(
      at: base.appending(path: "push"), withIntermediateDirectories: true)
    let json = """
      {"pending_register":true,"register_requests":1,"pending_unregister":false,\
      "registered_wakes":[],"pending_logout_clean_up":false,"kinds_shown":[]}
      """
    try Data(json.utf8).write(to: stateURL)

    #expect(store().read() == PushState.unreadable)
  }

  @Test("should drop a wake type, a slot and a kind it does not know")
  func unknownNames() throws {
    try FileManager.default.createDirectory(
      at: base.appending(path: "push"), withIntermediateDirectories: true)
    let json = """
      {"on":true,"apns_contacted":false,"pending_register":false,"register_requests":0,\
      "pending_unregister":false,"registered_wakes":["message","ring"],"current_key":"c","pending_logout_clean_up":false,\
      "kinds_shown":["CHAT","CALL","chat"]}
      """
    try Data(json.utf8).write(to: stateURL)

    let state = store().read()
    #expect(state.registeredWakes == [.message])
    #expect(state.currentKey == nil)
    #expect(state.kindsShown == [.chat])
  }

  @Test("should write no state for an update that changes nothing")
  func unchangedWritesNothing() throws {
    try store().update { $0 }

    #expect(!FileManager.default.fileExists(atPath: stateURL.path(percentEncoded: false)))
  }

  @Test("should wrap the register count at the end of a Kotlin Int, as Android does")
  func registerCountWraps() {
    let state = PushState(registerRequests: .max).requestingRegister()

    #expect(state.registerRequests == .min)
  }

  @Test("should be on its own app group directory in the extension and the app")
  func appGroupStore() throws {
    let store = try #require(PushStateStore.appGroup())

    let support = store.directory.deletingLastPathComponent()
    #expect(store.directory.lastPathComponent == "push")
    #expect(support.lastPathComponent == "Application Support")
    #expect(support.deletingLastPathComponent().lastPathComponent == "Library")
  }
}

/// Counts failures from many threads.
private final class Failures: Sendable {
  private let value = OSAllocatedUnfairLock(initialState: 0)

  func add() {
    value.withLock { $0 += 1 }
  }

  var count: Int { value.withLock { $0 } }
}

@Suite struct RingMarkTests {
  @Test("a mark lives two minutes, the newest eight stay and an id appears once")
  func marks() {
    let old = RingMark(id: "old", atMs: 0)
    #expect(RingMark.adding("new", to: [old], now: 120_000).map(\.id) == ["new"])
    #expect(RingMark.adding("new", to: [old], now: 119_999).map(\.id) == ["old", "new"])

    let nine = (0..<9).map { RingMark(id: "r\($0)", atMs: Int64($0)) }
    #expect(RingMark.adding("last", to: nine, now: 10).map(\.id).first == "r2")
    #expect(RingMark.adding("r8", to: nine, now: 10).map(\.id).filter { $0 == "r8" }.count == 1)
  }
}
