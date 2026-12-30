import FeatureLock
import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Security
import Testing
import os

@testable import NyxAppCore
@testable import NyxSecurity

/// The two times the integrity check runs again on its own: after a launch whose lock refused the
/// read of what was accepted, and after an erase the process outlives.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct IntegrityRecheckTests {
  @Test(
    "a locked launch checks once more as the phone opens, and takes its warning back",
    arguments: [true, false])
  func lockedLaunch(byUnlock: Bool) async throws {
    // Given - both findings accepted in an earlier run, and a launch on a locked phone
    let probe = BuildProbe(bundleIdentifier: "com.other.app", storeReceipt: nil)
    let app = try App(probe: probe)
    let earlier = SecurityPreferences(keychain: app.keychain)
    try earlier.acknowledge(.appChanged)
    try earlier.acknowledge(.unknownSource)
    app.keychain.setLocked(true)
    app.container.startProcess()
    app.warning.start()
    #expect(await waitUntil { app.warning.warningToShow != nil })

    // When - the phone opens
    app.keychain.setLocked(false)
    if byUnlock {
      app.harness.protectedData.change(available: true)
    } else {
      app.harness.lifecycle.foreground()
    }
    #expect(await waitUntil { app.warning.warningToShow == nil })

    // Then - one check more than the launch's, however often the app comes back
    for _ in 0..<3 { app.harness.lifecycle.foreground() }
    app.harness.protectedData.change(available: true)
    #expect(await !waitUntil(timeout: .milliseconds(200)) { probe.checks > 2 })
    #expect(probe.checks == 2)
  }

  @Test("an erase checks again, and the next account is told what the erased one had accepted")
  func afterErase() async throws {
    // Given - a changed build with a tool inside, both accepted
    let app = try App(
      probe: BuildProbe(bundleIdentifier: "com.other.app", images: ["/usr/lib/frida.dylib"]))
    try app.preferences.acknowledge(.appChanged)
    try app.preferences.acknowledge(.injectedTool)
    app.warning.start()
    app.warning.checkSecurity()
    #expect(await waitUntil { app.warning.securityState?.findings.isEmpty == false })
    #expect(app.warning.warningToShow == nil)

    // When
    let reset = InstallReset(
      stores: [app.keychain], marker: UntouchedMarker(),
      containerStores: UntouchedStores(failing: false), setupFlag: { false })
    try await app.container.makeDeviceWipe(installReset: reset).wipe()

    // Then
    #expect(await waitUntil { app.warning.warningToShow != nil })
    #expect(app.warning.pendingFindings == [.appChanged, .injectedTool])
  }
}

/// The container over a Keychain the test locks and a build it describes, with the policy of a
/// release build, and the app's warning.
@MainActor
private struct App {
  let harness: ContainerHarness
  let keychain = LockableKeychain()
  let preferences: SecurityPreferences
  let warning: SecurityWarningViewModel

  var container: AppContainer { harness.container }

  init(probe: BuildProbe) throws {
    harness = try ContainerHarness()
    let container = harness.container
    let preferences = SecurityPreferences(keychain: keychain)
    self.preferences = preferences
    _ = container.singles.value("securityPreferences") { preferences }
    _ = container.singles.value("securityManager") {
      SecurityManager(
        jailbreakDetector: JailbreakDetector(probe: UntouchedDevice()),
        appIntegrityChecker: AppIntegrityChecker(probe: probe, isDebugBuild: false),
        securityPreferences: preferences, clock: SystemClock(), isDebugBuild: false)
    }
    warning = AppShell(container: container).securityWarning
  }
}

/// A Keychain that refuses every call while the device is locked.
private final class LockableKeychain: KeychainStoring {
  private let memory = MemoryKeychain()
  private let locked = OSAllocatedUnfairLock(initialState: false)

  func setLocked(_ value: Bool) { locked.withLock { $0 = value } }

  private func open() throws {
    if locked.withLock({ $0 }) { throw KeychainError(status: errSecInteractionNotAllowed) }
  }

  func read(account: String) throws -> Data? {
    try open()
    return try memory.read(account: account)
  }

  func add(_ value: Data, account: String) throws -> Bool {
    try open()
    return try memory.add(value, account: account)
  }

  func write(_ value: Data, account: String) throws {
    try open()
    try memory.write(value, account: account)
  }

  func delete(account: String) throws {
    try open()
    try memory.delete(account: account)
  }

  func deleteAll() throws {
    try open()
    try memory.deleteAll()
  }
}

/// The app as the integrity checks see it, counting the checks: each one reads the loaded images
/// once.
private final class BuildProbe: AppIntegrityProbing {
  let bundleIdentifier: String?
  private let storeReceipt: String?
  private let images: [String]
  private let count = OSAllocatedUnfairLock(initialState: 0)

  init(bundleIdentifier: String, storeReceipt: String? = "receipt", images: [String] = []) {
    self.bundleIdentifier = bundleIdentifier
    self.storeReceipt = storeReceipt
    self.images = images
  }

  var checks: Int { count.withLock { $0 } }
  var isSimulator: Bool { false }
  func provisioningProfile() -> Data? { nil }
  func storeReceiptName() -> String? { storeReceipt }
  func isDebuggerAttached() -> Bool { false }

  func loadedImagePaths() -> [String] {
    count.withLock { $0 += 1 }
    return images
  }
}

/// A device with no sign of a jailbreak.
private struct UntouchedDevice: JailbreakProbing {
  func fileExists(atPath path: String) -> Bool { false }
  func canCreateFile(inDirectory path: String) -> Bool { false }
  func loadedImagePaths() -> [String] { [] }
  func canOpenURL(_ url: URL) async -> Bool { false }
}
