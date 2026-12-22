import Foundation
import NyxTestSupport
import Testing
import os

@testable import NyxAppCore
@testable import NyxSecurity

/// The app delegate's start: the container and the shell are made only once the Keychain an
/// earlier install left is emptied (`InstallReset`), so a reset that keeps throwing makes
/// nothing, no store of a key among it.
@MainActor
struct AppDelegateStartTests {
  /// Every container made, kept for the process, as `ContainerHarness` keeps its own.
  private static var kept: [AppContainer] = []

  /// The reset over `store` and `marker`, with no vault and no setup flag in an empty container.
  private static func reset(_ store: CountingKeychainStore, _ marker: InstallMarker) -> InstallReset
  {
    InstallReset(
      stores: [store], marker: marker,
      containerStores: FileContainerStores(root: TemporaryFolder("AppDelegateTests").url),
      setupFlag: { false })
  }

  @Test("a new install whose Keychain cannot be emptied makes no container, shell or key store")
  func resetThatThrowsMakesNothing() throws {
    // Given - a new install whose marker cannot be written
    let platform = try ContainerHarness().container.platform
    let store = CountingKeychainStore()
    let marker = InstallMarker(exists: false, failures: .max)
    let reset = Self.reset(store, marker)

    // When
    let made = NyxAppDelegate.make(platform: platform, reset: reset)

    // Then - each try emptied the store again, and nothing was made
    #expect(made == nil)
    #expect(store.deleteAllCount == NyxAppDelegate.resetAttempts)
    #expect(marker.createCount == NyxAppDelegate.resetAttempts)
  }

  @Test("a reset that throws and then goes through makes the container and the shell")
  func resetThatGoesThroughOnARetry() throws {
    // Given - a new install whose marker is written at the second try
    let platform = try ContainerHarness().container.platform
    let store = CountingKeychainStore()
    let marker = InstallMarker(exists: false, failures: 1)
    let reset = Self.reset(store, marker)

    // When
    let made = try #require(NyxAppDelegate.make(platform: platform, reset: reset))
    Self.kept.append(made.container)

    // Then - the store was emptied at each try, before anything was made
    #expect(store.deleteAllCount == 2)
    #expect(marker.createCount == 2)
    #expect(made.shell.container === made.container)
  }

  @Test("a marked install makes the container at once and empties nothing")
  func markedInstall() throws {
    // Given
    let platform = try ContainerHarness().container.platform
    let store = CountingKeychainStore()
    let marker = InstallMarker(exists: true, failures: 0)
    let reset = Self.reset(store, marker)

    // When
    let made = try #require(NyxAppDelegate.make(platform: platform, reset: reset))
    Self.kept.append(made.container)

    // Then
    #expect(store.deleteAllCount == 0)
    #expect(marker.createCount == 0)
  }
}

/// The launch handlers of the transfers' background tasks, which the system calls on a queue of
/// its own (`BGTaskScheduler.register(forTaskWithIdentifier:using:launchHandler:)` with no queue):
/// a handler isolated to the main actor would trap there. The system makes the tasks and a test
/// cannot, so the handler is handed stand-ins of two kinds.
struct BackgroundTaskLaunchTests {
  @Test("a launch handler runs on the system's queue, off the main actor")
  func runsOffTheMainActor() async {
    // Given
    let log = NameLog()
    let handler: @Sendable (LaunchedTask) -> Void = NyxAppDelegate.launchHandler(
      { (task: ProcessingTask) in log.record("ran \(task.name)") },
      otherwise: { log.record("failed \($0.name)") })

    // When - a queue of the system's launches a task of the handled kind and one of another kind
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .background).async {
        handler(ProcessingTask(name: "queued"))
        handler(LaunchedTask(name: "refresh"))
        continuation.resume()
      }
    }

    // Then
    #expect(log.all == ["ran queued", "failed refresh"])
  }

  @Test("the delegate registers no closure of its own as a launch handler")
  func registersNoClosureOfItsOwn() throws {
    let code = try #require(
      try SourceScan.code(of: "Packages/NyxKit/Sources/NyxAppCore/AppDelegate.swift"))
    #expect(code.matches(of: /\.register\(/).count == 5)
    // A trailing closure, or one written in the call, would be isolated to the main actor
    #expect(code.matches(of: /\.register\([^()]*\)\s*\{/).isEmpty)
    #expect(code.matches(of: /launchHandler:\s*\{/).isEmpty)
  }
}

/// A Keychain store that holds nothing and counts its removals of everything.
private final class CountingKeychainStore: KeychainStoring {
  private let removals = OSAllocatedUnfairLock(initialState: 0)

  var deleteAllCount: Int { removals.withLock { $0 } }

  func read(account: String) throws -> Data? { nil }

  func add(_ value: Data, account: String) throws -> Bool { true }

  func write(_ value: Data, account: String) throws {}

  func delete(account: String) throws {}

  func deleteAll() throws {
    removals.withLock { $0 += 1 }
  }
}

/// An install marker that is there or not, and whose first `failures` writes throw.
private final class InstallMarker: InstallMarking {
  private struct State {
    var exists: Bool
    var failures: Int
    var creates = 0
  }

  private let state: OSAllocatedUnfairLock<State>

  init(exists: Bool, failures: Int) {
    state = OSAllocatedUnfairLock(initialState: State(exists: exists, failures: failures))
  }

  /// How many writes were tried.
  var createCount: Int { state.withLock { $0.creates } }

  func exists() -> Bool {
    state.withLock { $0.exists }
  }

  func create() throws {
    let fails = state.withLock { state in
      state.creates += 1
      guard state.failures > 0 else {
        state.exists = true
        return false
      }
      state.failures -= 1
      return true
    }
    if fails { throw CocoaError(.fileWriteNoPermission) }
  }

  func remove() throws {
    state.withLock { $0.exists = false }
  }
}

/// A task the system launched, of no kind a handler runs.
private class LaunchedTask: @unchecked Sendable {
  let name: String

  init(name: String) {
    self.name = name
  }
}

/// A task of the kind the handler runs.
private final class ProcessingTask: LaunchedTask, @unchecked Sendable {}
