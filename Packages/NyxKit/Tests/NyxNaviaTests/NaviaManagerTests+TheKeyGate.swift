import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNavia

/// The tests of `NaviaManagerTests` on the key gate; errors; cancellation; seed and native lifecycle; concurrency of the actor.
extension NaviaManagerTests {
  // MARK: The key gate

  /// Runs the nine lazy operations, which open Navia on demand, and returns what each one threw.
  func lazyFailures(_ manager: NaviaManager) async -> [(any Error)?] {
    var failures: [(any Error)?] = []
    failures.append(
      await failureOf { _ = try await manager.generateDid(uri: NaviaFixture.serviceEndpoint) })
    failures.append(
      await failureOf {
        _ = try await manager.packRouted(
          NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
      })
    failures.append(
      await failureOf {
        _ = try await manager.packDirect(
          NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.mediatorDID)
      })
    failures.append(
      await failureOf {
        try await manager.insert(
          category: NaviaFixture.category, key: NaviaFixture.key, value: NaviaFixture.storedValue)
      })
    failures.append(
      await failureOf {
        _ = try await manager.get(category: NaviaFixture.category, key: NaviaFixture.key)
      })
    failures.append(
      await failureOf {
        try await manager.update(
          category: NaviaFixture.category, key: NaviaFixture.key, value: NaviaFixture.storedValue)
      })
    failures.append(
      await failureOf {
        try await manager.remove(category: NaviaFixture.category, key: NaviaFixture.key)
      })
    failures.append(
      await failureOf {
        try await manager.insertBatch(
          category: NaviaFixture.category, items: [(NaviaFixture.key, NaviaFixture.storedValue)])
      })
    failures.append(
      await failureOf {
        _ = try await manager.getBatch(category: NaviaFixture.category, keys: [NaviaFixture.key])
      })
    return failures
  }

  @Test("initialize with the key gate closed is refused before it builds or opens, unwrapped")
  func initializeRefused() async throws {
    // Given - no PIN in this process
    keyGate.close()
    let manager = manager()

    // When
    let thrown = await failureOf { try await manager.initialize() }

    // Then - the gate's own error, not "Failed to initialize Navia"
    let refusal = try #require(thrown as? KeyGateClosedError, "got \(String(describing: thrown))")
    #expect(refusal.site == .naviaOpen)
    #expect(navia.callNames.isEmpty)
    #expect(navia.constructedCount == 0)
    #expect(await manager.isInitialized() == false)
    #expect(keyGate.refusalCount(.naviaOpen) == 1)
    #expect(!FileManager.default.fileExists(atPath: storage.directory.path(percentEncoded: false)))
  }

  @Test("every lazy operation with the key gate closed is refused and opens nothing")
  func lazyOperationsRefused() async {
    // Given
    keyGate.close()
    let manager = manager()

    // When
    let failures = await lazyFailures(manager)

    // Then
    #expect(failures.count == 9)
    for failure in failures {
      #expect(failure is KeyGateClosedError, "got \(String(describing: failure))")
    }
    #expect(navia.callNames.isEmpty)
    #expect(navia.constructedCount == 0)
    #expect(await manager.isInitialized() == false)
    #expect(keyGate.refusalCount(.naviaOpen) == 9)
  }

  @Test("a lazy operation after the session close is refused and does not reopen Navia")
  func lazyOperationAfterSessionClose() async throws {
    // Given - a session that opened Navia, then closed: the gate shut, then Navia
    let manager = try await initializedManager()
    keyGate.close()
    await manager.close()
    navia.clearCalls()
    let constructedBefore = navia.constructedCount

    // When - a message handler still running after the close reads the store
    let thrown = await failureOf {
      _ = try await manager.get(category: NaviaFixture.category, key: NaviaFixture.key)
    }

    // Then
    #expect(thrown is KeyGateClosedError, "got \(String(describing: thrown))")
    #expect(navia.callNames.isEmpty)
    #expect(navia.constructedCount == constructedBefore)
    #expect(await manager.isInitialized() == false)
  }

  @Test("an open Navia keeps working after the gate closes, until it is closed")
  func openNaviaOutlivesTheGate() async throws {
    // Given - the gate closed at the session close, Navia not closed yet
    let manager = try await initializedManager()
    keyGate.close()

    // When - the socket's ACK and a handler's store read run in that window
    let packed = try await manager.packDirectIfOpen(
      NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.mediatorDID)
    let stored = try await manager.get(category: NaviaFixture.category, key: NaviaFixture.key)

    // Then - what is open stays usable; the gate refuses only a new open
    #expect(packed == NaviaFixture.packed)
    #expect(stored == NaviaFixture.storedValue)
    #expect(navia.callNames == ["packDirect", "get"])
    #expect(keyGate.refusalCount() == 0)
  }

  @Test("the gate closing between the open check and the seed read leaves Navia closed")
  func gateClosesBeforeSeedRead() async throws {
    // Given - a session close that lands while the instance is being built
    let manager = manager()
    navia.onConstruct { [keyGate] in keyGate.close() }

    // When
    let thrown = await failureOf { try await manager.initialize() }

    // Then - initialize wraps this second refusal by its type and does not attach it, the
    // unpublished instance is released, and Navia stays closed
    let wrapped = try #require(
      thrown as? NaviaInitializationError, "got \(String(describing: thrown))")
    #expect(wrapped.message == "Failed to initialize Navia: KeyGateClosedError")
    #expect(navia.callNames == [FakeNavia.constructor, FakeNavia.release])
    expectThreading()
    #expect(await manager.isInitialized() == false)
    #expect(keyGate.checkCount(.naviaOpen) == 2)
    #expect(keyGate.refusalCount(.naviaOpen) == 1)
  }

  @Test("a refused open does not stop the next PIN from opening Navia")
  func refusedOpenThenPIN() async throws {
    // Given - refused while closed
    keyGate.close()
    let manager = manager()
    _ = await failureOf { try await manager.initialize() }

    // When - the next PIN loads the keys and opens the gate
    keyGate.load(.testKeys(naviaSeed: NaviaFixture.seed))
    try keyGate.open()
    try await manager.initialize()

    // Then
    #expect(await manager.isInitialized())
    #expect(navia.callNames == [FakeNavia.constructor, "open"])
  }

  @Test("a failure of a call on an open Navia is not reported as closed")
  func otherFailureIsNotClosed() async throws {
    let manager = try await initializedManager()
    navia.setBehaviour("unpack") { _ in throw TestFailure("unexpected state") }

    let thrown = await failureOf { _ = try await manager.unpackMessageIfOpen(NaviaFixture.packed) }

    #expect(thrown as? TestFailure == TestFailure("unexpected state"))
    #expect(!(thrown is NaviaClosedError), "an open Navia was reported closed")
    #expect(await manager.isInitialized())
  }

  // MARK: Errors

  @Test("a DidCommError from any operation reaches the caller as it is")
  func didCommErrorsReachTheCaller() async throws {
    let manager = try await initializedManager()
    let cases: [(String, DidCommError, () async throws -> Void)] = [
      (
        "generateDid", .DidGenerationError(message: "DID generation error: resolver"),
        { _ = try await manager.generateDid(uri: NaviaFixture.serviceEndpoint) }
      ),
      (
        "packRouted", .PackingError(message: "Packing error: unknown recipient"),
        {
          _ = try await manager.packRouted(
            NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
        }
      ),
      (
        "packDirect", .PackingError(message: "Packing error: unknown mediator"),
        {
          _ = try await manager.packDirect(
            NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.mediatorDID)
        }
      ),
      (
        "packRouted", .NotRoutable(message: "Not routable: no mediator in the DID document"),
        {
          _ = try await manager.packRouted(
            NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
        }
      ),
      (
        "unpack", .UnpackingError(message: "Unpacking error: Malformed message"),
        { _ = try await manager.unpackMessageIfOpen(NaviaFixture.packed) }
      ),
      (
        "unpack", .SenderNotProven(message: "Sender not proven"),
        { _ = try await manager.unpackMessageIfOpen(NaviaFixture.packed) }
      ),
      (
        "unpack", .Expired(message: "Message expired"),
        { _ = try await manager.unpackMessageIfOpen(NaviaFixture.packed) }
      ),
      (
        "unpack", .NotYetValid(message: "Message not yet valid"),
        { _ = try await manager.unpackMessageIfOpen(NaviaFixture.packed) }
      ),
      // NaviaRepositoryImpl turns exactly this message into a success with nil.
      (
        "get", .DatabaseError(message: "Database error: Item not found"),
        { _ = try await manager.get(category: NaviaFixture.category, key: NaviaFixture.key) }
      ),
      (
        "insert", .DatabaseError(message: "Database error: locked"),
        {
          try await manager.insert(
            category: NaviaFixture.category, key: NaviaFixture.key,
            value: NaviaFixture.storedValue)
        }
      ),
      (
        "update", .ValidationError(message: "Validation error: empty key"),
        {
          try await manager.update(
            category: NaviaFixture.category, key: NaviaFixture.key,
            value: NaviaFixture.storedValue)
        }
      ),
      (
        "remove", .GeneralError(message: "General error: Not initialized"),
        { try await manager.remove(category: NaviaFixture.category, key: NaviaFixture.key) }
      ),
      (
        "insertBatch", .DatabaseError(message: "Database error: batch"),
        {
          try await manager.insertBatch(
            category: NaviaFixture.category, items: [(NaviaFixture.key, NaviaFixture.storedValue)])
        }
      ),
      (
        "getBatch", .ParsingError(message: "Parsing error: bad row"),
        {
          _ = try await manager.getBatch(
            category: NaviaFixture.category, keys: [NaviaFixture.key])
        }
      ),
      (
        "packRouted", .PackingError(message: "Packing error: unknown sender"),
        {
          _ = try await manager.packRoutedIfOpen(
            NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
        }
      ),
      (
        "packDirect", .PackingError(message: "Packing error: unknown sender"),
        {
          _ = try await manager.packDirectIfOpen(
            NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.mediatorDID)
        }
      ),
      (
        "unpack", .UnpackingError(message: "Unpacking error: no keys"),
        { _ = try await manager.unpackMessageIfOpen(NaviaFixture.packed) }
      ),
      (
        "get", .DatabaseError(message: "Database error: Item not found"),
        { _ = try await manager.getIfOpen(category: NaviaFixture.category, key: NaviaFixture.key) }
      ),
      (
        "insert", .DatabaseError(message: "Database error: duplicate key"),
        {
          try await manager.insertIfOpen(
            category: NaviaFixture.category, key: NaviaFixture.key,
            value: NaviaFixture.storedValue)
        }
      ),
      (
        "update", .DatabaseError(message: "Database error: Item not found"),
        {
          try await manager.updateIfOpen(
            category: NaviaFixture.category, key: NaviaFixture.key,
            value: NaviaFixture.storedValue)
        }
      ),
      (
        "remove", .DatabaseError(message: "Database error: locked"),
        { try await manager.removeIfOpen(category: NaviaFixture.category, key: NaviaFixture.key) }
      ),
    ]

    for (method, failure, call) in cases {
      navia.setBehaviour(method) { _ in throw failure }

      let thrown = await failureOf(call)

      #expect(thrown as? DidCommError == failure, "\(method) changed or swallowed the failure")
      navia.setBehaviour(method, nil)
    }
  }

  @Test("initialize wraps a DidCommError from open in a NaviaInitializationError")
  func initializeWrapsOpenFailure() async throws {
    let failure = DidCommError.DatabaseError(message: "Database error: wrong key")
    navia.setBehaviour("open") { _ in throw failure }
    let manager = manager()

    let thrown = await failureOf { try await manager.initialize() }

    // By type only: Navia's text can quote DIDs, and the message travels on into state
    let wrapped = try #require(
      thrown as? NaviaInitializationError, "got \(String(describing: thrown))")
    #expect(wrapped.message == "Failed to initialize Navia: DatabaseError")
    #expect(wrapped.description == wrapped.message)
    #expect(Mirror(reflecting: wrapped).children.map(\.label) == ["message"])
    #expect(await manager.isInitialized() == false)
  }

  @Test("a failure preparing the store's directory fails initialize before an instance is built")
  func storageFailure() async throws {
    // A regular file where the directory's parent has to be
    let blocker = folder.url.appending(path: "blocker", directoryHint: .notDirectory)
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    try Data([1]).write(to: blocker)
    let manager = manager(storage: NaviaStorage(directory: blocker.appending(path: "navia")))

    let thrown = await failureOf { try await manager.initialize() }

    let wrapped = try #require(
      thrown as? NaviaInitializationError, "got \(String(describing: thrown))")
    #expect(wrapped.message.hasPrefix("Failed to initialize Navia: "))
    #expect(!wrapped.message.contains("blocker"))
    #expect(navia.constructedCount == 0)
    #expect(await manager.isInitialized() == false)
  }

  // MARK: Cancellation

  @Test("cancelling a caller parked in a Navia call propagates CancellationError once it returns")
  func cancelParkedCall() async throws {
    let manager = try await initializedManager()
    let gate = TestGate()
    navia.setBehaviour("unpack", parked(at: gate))
    let caller = Task { try await manager.unpackMessageIfOpen(NaviaFixture.packed) }
    #expect(await waitUntil { navia.callNames == ["unpack"] }, "the caller never reached Navia")

    caller.cancel()
    gate.open()
    let thrown = await failureOf { _ = try await caller.value }

    #expect(thrown is CancellationError, "got \(String(describing: thrown))")
    #expect(caller.isCancelled)
  }

  @Test("a cancelled task's operations throw CancellationError and never call Navia")
  func cancelledTaskCallsNothing() async throws {
    let open = try await initializedManager()
    let cold = manager()

    let failures = await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      var failures = await lazyFailures(open) + ifOpenFailures(open)
      failures.append(await failureOf { try await open.removeDidKeysIfOpen(NaviaFixture.ownDID) })
      failures.append(await failureOf { try await cold.initialize() })
      failures += await lazyFailures(cold)
      return failures
    }.value

    #expect(failures.count == 27)
    for failure in failures {
      #expect(failure is CancellationError, "got \(String(describing: failure))")
    }
    #expect(navia.callNames.isEmpty)
    #expect(navia.constructedCount == 1)
    #expect(await open.isInitialized())
    #expect(await cold.isInitialized() == false)
  }

  @Test("cancelling initialize while the store opens propagates CancellationError, unwrapped")
  func cancelInitialize() async throws {
    let gate = TestGate()
    navia.setBehaviour("open", parked(at: gate))
    let manager = manager()
    let caller = Task { try await manager.initialize() }
    #expect(
      await waitUntil {
        navia.callNames == [FakeNavia.constructor, "open"]
      })

    caller.cancel()
    gate.open()
    let thrown = await failureOf { try await caller.value }

    #expect(thrown is CancellationError, "got \(String(describing: thrown))")
    #expect(await manager.isInitialized() == false)
    #expect(logSink.messages(at: .error).isEmpty)

    // The cancelled attempt released the lock, so the next one goes through.
    navia.setBehaviour("open", nil)
    try await manager.initialize()
    #expect(await manager.isInitialized())
  }

  // MARK: Seed and native lifecycle

  /// `open` got the gate's seed intact, which keeps a manager that wipes the seed before `open`
  /// from passing.
  func expectSeedHandedToOpen(
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    #expect(
      navia.seedsSeenByOpen == [NaviaFixture.seed], "open did not get the gate's seed",
      sourceLocation: sourceLocation)
  }

  @Test("initialize hands the gate's seed to open")
  func seedWiped() async throws {
    try await manager().initialize()

    expectSeedHandedToOpen()
  }

  @Test("initialize hands open the seed also when open fails")
  func seedWipedOnFailure() async {
    navia.setBehaviour("open") { _ in
      throw DidCommError.DatabaseError(message: "Database error: wrong key")
    }

    #expect(await failureOf { try await manager().initialize() } != nil)

    expectSeedHandedToOpen()
  }

  @Test("a failing open releases the instance it built and the failure still reaches the caller")
  func failingOpenReleases() async throws {
    let failure = DidCommError.DatabaseError(message: "Database error: wrong key")
    navia.setBehaviour("open") { _ in throw failure }
    let manager = manager()

    let thrown = await failureOf { try await manager.initialize() }

    let wrapped = try #require(thrown as? NaviaInitializationError)
    #expect(wrapped.message == "Failed to initialize Navia: DatabaseError")
    #expect(Mirror(reflecting: wrapped).children.map(\.label) == ["message"])
    #expect(
      navia.callNames == [FakeNavia.constructor, "open", FakeNavia.release])
    expectThreading()
    #expect(navia.liveCount == 0)
    #expect(await manager.isInitialized() == false)
  }

  @Test("cancelling initialize while open is parked releases the instance")
  func cancelledOpenReleases() async throws {
    let gate = TestGate()
    navia.setBehaviour("open", parked(at: gate))
    let manager = manager()
    let caller = Task { try await manager.initialize() }
    #expect(
      await waitUntil {
        navia.callNames == [FakeNavia.constructor, "open"]
      })

    caller.cancel()
    gate.open()
    let thrown = await failureOf { try await caller.value }

    #expect(thrown is CancellationError, "got \(String(describing: thrown))")
    #expect(
      navia.callNames == [FakeNavia.constructor, "open", FakeNavia.release])
    expectThreading()
    #expect(navia.liveCount == 0)
    expectSeedHandedToOpen()
    #expect(await manager.isInitialized() == false)
  }

  @Test("a manager that goes away releases its open instance on its queue")
  func managerDeinitReleases() async throws {
    var manager: NaviaManager? = try await initializedManager()
    #expect(await manager?.isInitialized() == true)

    manager = nil

    #expect(await waitUntil { navia.callNames == [FakeNavia.release] })
    expectThreading()
    #expect(navia.liveCount == 0)
  }

  // MARK: Concurrency of the actor

  @Test("a call parked in Navia holds up no other call")
  func parkedCallHoldsUpNothing() async throws {
    let manager = try await initializedManager()
    let gate = TestGate()
    navia.setBehaviour("unpack", parked(at: gate))
    let unpacking = Task { try await manager.unpackMessageIfOpen(NaviaFixture.packed) }
    #expect(await waitUntil { navia.callNames == ["unpack"] })

    let value = try await manager.get(category: NaviaFixture.category, key: NaviaFixture.key)

    #expect(value == NaviaFixture.storedValue)
    gate.open()
    #expect(try await unpacking.value == NaviaFixture.unpacked)
  }

  @Test("initializes that overlap build one instance")
  func overlappingInitializes() async throws {
    let gate = TestGate()
    navia.setBehaviour("open", parked(at: gate))
    let manager = manager()
    let first = Task { try await manager.initialize() }
    #expect(await waitUntil { navia.callNames.last == "open" })
    let second = Task { try await manager.initialize() }
    let third = Task {
      _ = try await manager.get(category: NaviaFixture.category, key: NaviaFixture.key)
    }

    gate.open()
    try await first.value
    try await second.value
    try await third.value

    #expect(navia.constructedCount == 1)
    #expect(navia.callNames == [FakeNavia.constructor, "open", "get"])
    #expect(logSink.messages(at: .debug).contains("Navia already initialized"))
  }

  @Test("close waits for an initialize under way, then closes what it opened")
  func closeWaitsForInitialize() async throws {
    let gate = TestGate()
    navia.setBehaviour("open", parked(at: gate))
    let manager = manager()
    let initializing = Task { try await manager.initialize() }
    #expect(await waitUntil { navia.callNames.last == "open" })
    let closed = OSAllocatedUnfairLock(initialState: false)
    let closing = Task {
      await manager.close()
      closed.withLock { $0 = true }
    }

    try await Task.sleep(for: .milliseconds(50))
    #expect(!closed.withLock { $0 }, "close did not wait for the open")
    gate.open()
    try await initializing.value
    await closing.value

    #expect(await manager.isInitialized() == false)
    #expect(
      navia.callNames == [FakeNavia.constructor, "open", FakeNavia.release])
    #expect(navia.liveCount == 0)
  }

  @Test("a cancelled caller of close still closes Navia")
  func cancelledCloseCloses() async throws {
    let gate = TestGate()
    navia.setBehaviour("open", parked(at: gate))
    let manager = manager()
    let initializing = Task { try await manager.initialize() }
    #expect(await waitUntil { navia.callNames.last == "open" })
    let closing = Task { await manager.close() }

    closing.cancel()
    gate.open()
    try await initializing.value
    await closing.value

    #expect(await manager.isInitialized() == false)
    #expect(navia.callNames.last == FakeNavia.release)
    #expect(navia.liveCount == 0)
  }
}
