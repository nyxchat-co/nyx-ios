import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNavia

/// The port of nyx-android's `NaviaManagerTest`, with `FakeNavia` where it mocks the construction
/// of `DidComInterface`.
///
/// Android's tests pin that every call into Navia runs on the injected IO dispatcher. This suite
/// runs on the main actor, as a view model calls, and pins that nothing reaches Navia on the main
/// thread and that what blocks (building an instance and releasing an instance)
/// runs on the manager's queue. The lifecycle is Android's: the seed reaches `open` intact and is
/// read from the key gate, and an instance that a failed or cancelled open built is released. The
/// wipe of the seed copy after `open` is not tested here: the gate hands out a fresh buffer, which
/// no test can reach (`KeyGateTests` covers the copies).
///
/// Not ported, as the Swift bindings have no `destroy()` and a release cannot fail:
/// - `close still swallows a failing destroy and resets the state`
/// - `a destroy that fails during cleanup never replaces the open failure`
///
/// `a call whose interface is destroyed by a concurrent close surfaces as NaviaClosedException`
/// becomes `a call in flight when close runs finishes on its instance`: a call holds its
/// instance, so a close cannot take it away under the call.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NaviaManagerTests {
  let navia = FakeNavia()
  let keyGate = KeyGate.opened(.testKeys(naviaSeed: NaviaFixture.seed))
  let folder = TemporaryFolder("NyxNaviaTests")
  let logSink = RecordingLogSink()

  var storage: NaviaStorage {
    NaviaStorage(directory: folder.url.appending(path: "navia", directoryHint: .isDirectory))
  }

  func manager(storage: NaviaStorage? = nil) -> NaviaManager {
    NaviaManager(
      keyGate: keyGate,
      mediatorOrigin: NaviaFixture.mediatorOrigin, storage: storage ?? self.storage,
      makeInterface: navia.factory, queue: navia.queue, log: logSink.log(.navia))
  }

  func initializedManager() async throws -> NaviaManager {
    let manager = manager()
    try await manager.initialize()
    navia.clearCalls()
    return manager
  }

  // MARK: The instrument

  @Test("the recorder flags only the work the manager's queue runs, and the main thread's work")
  func recorder() async {
    navia.record("main")
    await withCheckedContinuation { continuation in
      navia.queue.async { [navia] in
        navia.record("queue")
        continuation.resume()
      }
    }

    #expect(!navia.isOnQueue)
    #expect(navia.calls.map(\.name) == ["main", "queue"])
    #expect(navia.calls.map(\.onQueue) == [false, true])
    #expect(navia.calls.map(\.onMain) == [true, false])
  }

  // MARK: initialize / close

  @Test(
    "initialize builds the instance and opens the store with the gate's seed, off the main thread")
  func initializeOpens() async throws {
    let manager = manager()

    try await manager.initialize()

    #expect(navia.callNames == [FakeNavia.constructor, "open"])
    expectThreading()
    #expect(await manager.isInitialized())
    let path = storage.databaseURL.path(percentEncoded: false)
    #expect(navia.calls.first?.args == [path])
    #expect(navia.calls.last?.args == [path])
    #expect(navia.seedsSeenByOpen == [NaviaFixture.seed])
  }

  @Test("a first operation on a cold manager opens Navia before calling it")
  func firstOperationOpens() async throws {
    let manager = manager()

    _ = try await manager.packRouted(
      NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)

    #expect(navia.callNames == [FakeNavia.constructor, "open", "packRouted"])
    expectThreading()
  }

  @Test("close releases the instance on the manager's queue")
  func closeReleases() async throws {
    let manager = try await initializedManager()

    await manager.close()

    #expect(navia.callNames == [FakeNavia.release])
    expectThreading()
    #expect(await manager.isInitialized() == false)
    #expect(navia.liveCount == 0)
  }

  // MARK: Operations

  @Test("generateDid calls Navia off the main thread")
  func generateDid() async throws {
    let manager = try await initializedManager()

    let did = try await manager.generateDid(
      uri: NaviaFixture.serviceEndpoint, routingKeys: [NaviaFixture.routingKey])

    #expect(did == NaviaFixture.generatedDID)
    expectOnlyCall("generateDid", args: [NaviaFixture.serviceEndpoint, NaviaFixture.routingKey])
  }

  @Test("generateDid passes no routing keys by default")
  func generateDidWithoutRoutingKeys() async throws {
    let manager = try await initializedManager()

    _ = try await manager.generateDid(uri: NaviaFixture.serviceEndpoint)

    expectOnlyCall("generateDid", args: [NaviaFixture.serviceEndpoint])
  }

  @Test("packRouted calls Navia off the main thread and returns the frame with its ACK id")
  func packRouted() async throws {
    let manager = try await initializedManager()

    let routed = try await manager.packRouted(
      NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)

    #expect(routed == RoutedFrame(frame: NaviaFixture.packed, ackId: NaviaFixture.ackId))
    expectOnlyCall("packRouted", args: [NaviaFixture.ownDID, NaviaFixture.peerDID])
    #expect(
      navia.packedMessages == [
        OutgoingDIDCommMessage(
          id: "m-1", msgType: "https://didcomm.org/basicmessage/2.0/message", body: "hi",
          from: NaviaFixture.ownDID, to: [NaviaFixture.peerDID])
      ])
  }

  @Test(
    "packRouted refuses a frame for a recipient on another mediator, and a build with no mediator")
  func packRoutedRefusesAForeignMediator() async throws {
    let manager = try await initializedManager()
    navia.routedServiceEndpoint = "https://other-mediator.example/didcomm"

    let foreign = await failureOf {
      _ = try await manager.packRouted(
        NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
    }
    navia.routedServiceEndpoint = NaviaFixture.serviceEndpoint
    let noOrigin = NaviaManager(
      keyGate: keyGate, mediatorOrigin: MediatorOriginConfig(origin: nil),
      storage: storage, makeInterface: navia.factory, queue: navia.queue,
      log: logSink.log(.navia))
    let unconfigured = await failureOf {
      _ = try await noOrigin.packRouted(
        NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
    }

    #expect(foreign is ForeignMediatorError, "got \(String(describing: foreign))")
    #expect(unconfigured is ForeignMediatorError, "got \(String(describing: unconfigured))")
  }

  @Test("packDirect calls Navia off the main thread and returns the frame")
  func packDirect() async throws {
    let manager = try await initializedManager()

    let packed = try await manager.packDirect(
      NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.mediatorDID)

    #expect(packed == NaviaFixture.packed)
    expectOnlyCall("packDirect", args: [NaviaFixture.ownDID, NaviaFixture.mediatorDID])
  }

  @Test("packRouted passes an object body to Navia as its JSON text, id and all")
  func packRoutedPassesAnObjectBody() async throws {
    let manager = try await initializedManager()
    let replyBody =
      #"{"text":"yes","reply_to":{"id":"m-0","from":"did:peer:2.peer","kind":"text","text":"coffee?"}}"#
    var envelope = JSONObject()
    envelope.put("id", "m-2")
    envelope.put("type", "https://example.org/protocols/basic/1.0/message")
    envelope.put("body", try JSONObject(parsing: replyBody))
    let plaintext = try #require(envelope.serialized())

    _ = try await manager.packRouted(
      plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)

    let sent = try #require(navia.packedMessages.first)
    #expect(sent.id == "m-2")
    #expect(try JSONObject(parsing: sent.body).serialized() == replyBody)
    #expect(sent.body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{"))
  }

  @Test("unpackMessageIfOpen calls Navia off the main thread")
  func unpackMessage() async throws {
    let manager = try await initializedManager()

    let unpacked = try await manager.unpackMessageIfOpen(NaviaFixture.packed)

    #expect(unpacked == NaviaFixture.unpacked)
    expectOnlyCall("unpack", args: [NaviaFixture.packed])
  }

  @Test("insert calls Navia off the main thread")
  func insert() async throws {
    let manager = try await initializedManager()

    try await manager.insert(
      category: NaviaFixture.category, key: NaviaFixture.key, value: NaviaFixture.storedValue)

    expectOnlyCall(
      "insert", args: [NaviaFixture.category, NaviaFixture.key, NaviaFixture.storedValue])
  }

  @Test("get calls Navia off the main thread")
  func get() async throws {
    let manager = try await initializedManager()

    let value = try await manager.get(category: NaviaFixture.category, key: NaviaFixture.key)

    #expect(value == NaviaFixture.storedValue)
    expectOnlyCall("get", args: [NaviaFixture.category, NaviaFixture.key])
  }

  @Test("update calls Navia off the main thread")
  func update() async throws {
    let manager = try await initializedManager()

    try await manager.update(
      category: NaviaFixture.category, key: NaviaFixture.key, value: NaviaFixture.storedValue)

    expectOnlyCall(
      "update", args: [NaviaFixture.category, NaviaFixture.key, NaviaFixture.storedValue])
  }

  @Test("remove calls Navia off the main thread")
  func remove() async throws {
    let manager = try await initializedManager()

    try await manager.remove(category: NaviaFixture.category, key: NaviaFixture.key)

    expectOnlyCall("remove", args: [NaviaFixture.category, NaviaFixture.key])
  }

  @Test("insertBatch calls Navia off the main thread")
  func insertBatch() async throws {
    let manager = try await initializedManager()

    try await manager.insertBatch(
      category: NaviaFixture.category, items: [(NaviaFixture.key, NaviaFixture.storedValue)])

    expectOnlyCall(
      "insertBatch", args: [NaviaFixture.category, NaviaFixture.key, NaviaFixture.storedValue])
  }

  @Test("getBatch calls Navia off the main thread")
  func getBatch() async throws {
    let manager = try await initializedManager()

    let values = try await manager.getBatch(
      category: NaviaFixture.category, keys: [NaviaFixture.key])

    #expect(values.map { [$0.key, $0.value] } == [[NaviaFixture.key, NaviaFixture.storedValue]])
    expectOnlyCall("getBatch", args: [NaviaFixture.category, NaviaFixture.key])
  }

  @Test("getBatch keeps a repeated key's first place and its last value, keys being code units")
  func getBatchAssociates() async throws {
    // The precomposed é and e followed by a combining acute are equal Swift strings, and two
    // keys of Kotlin's map
    let precomposed = "caf\u{E9}"
    let decomposed = "cafe\u{301}"
    navia.setBatch([
      (precomposed, "1"), ("other", "2"), (decomposed, "3"), (precomposed, "4"),
    ])
    let manager = try await initializedManager()

    let values = try await manager.getBatch(
      category: NaviaFixture.category, keys: [precomposed, "other", decomposed])

    let expectedKeys = [precomposed, "other", decomposed].map { Array($0.utf8) }
    #expect(values.map { Array($0.key.utf8) } == expectedKeys)
    #expect(values.map(\.value) == ["4", "2", "3"])
  }

  @Test("exportEntries calls Navia off the main thread and returns the entries as they are")
  func exportEntries() async throws {
    navia.exported = [
      NaviaRawEntry(key: "k1", value: [1, 2, 3]), NaviaRawEntry(key: "k2", value: []),
    ]
    let manager = try await initializedManager()

    let entries = try await manager.exportEntries(category: NaviaFixture.category)

    #expect(entries == navia.exported)
    expectOnlyCall("exportEntries", args: [NaviaFixture.category])
  }

  @Test("importEntries calls Navia off the main thread and hands over the entries untouched")
  func importEntries() async throws {
    let manager = try await initializedManager()
    let entries = [NaviaRawEntry(key: "k1", value: [9, 8]), NaviaRawEntry(key: "k2", value: [0])]

    try await manager.importEntries(category: NaviaFixture.category, entries: entries)

    #expect(navia.imported == entries)
    expectOnlyCall("importEntries", args: [NaviaFixture.category, "k1", "k2"])
  }

  @Test("an entry's description shows no byte of its value")
  func rawEntryDescription() {
    let entry = NaviaRawEntry(key: "did:peer:2.x#key-1", value: [0xDE, 0xAD, 0xBE, 0xEF])

    #expect(!entry.description.contains("DE"))
    #expect(!entry.description.contains("222"))
    #expect(!entry.description.contains("key-1"))
  }

  // MARK: Operations that never open Navia

  /// Runs the six `IfOpen` operations of Android's test and returns what each one threw.
  func ifOpenFailures(_ manager: NaviaManager) async -> [(any Error)?] {
    var failures: [(any Error)?] = []
    failures.append(
      await failureOf {
        _ = try await manager.packRoutedIfOpen(
          NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
      })
    failures.append(
      await failureOf {
        _ = try await manager.packDirectIfOpen(
          NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.mediatorDID)
      })
    failures.append(
      await failureOf { _ = try await manager.unpackMessageIfOpen(NaviaFixture.packed) })
    failures.append(
      await failureOf {
        _ = try await manager.getIfOpen(category: NaviaFixture.category, key: NaviaFixture.key)
      })
    failures.append(
      await failureOf {
        try await manager.insertIfOpen(
          category: NaviaFixture.category, key: NaviaFixture.key, value: NaviaFixture.storedValue)
      })
    failures.append(
      await failureOf {
        try await manager.updateIfOpen(
          category: NaviaFixture.category, key: NaviaFixture.key, value: NaviaFixture.storedValue)
      })
    failures.append(
      await failureOf {
        try await manager.removeIfOpen(category: NaviaFixture.category, key: NaviaFixture.key)
      })
    return failures
  }

  @Test("the IfOpen operations on a cold manager throw NaviaClosedError and build or open nothing")
  func ifOpenOnColdManager() async {
    let manager = manager()

    let failures = await ifOpenFailures(manager)

    #expect(failures.count == 7)
    for failure in failures {
      #expect(failure is NaviaClosedError, "got \(String(describing: failure))")
    }
    #expect(navia.callNames.isEmpty)
    #expect(navia.constructedCount == 0)
    #expect(await manager.isInitialized() == false)
  }

  @Test("the IfOpen operations after close throw NaviaClosedError and do not reopen")
  func ifOpenAfterClose() async throws {
    let manager = try await initializedManager()
    await manager.close()
    navia.clearCalls()
    let constructedBefore = navia.constructedCount

    let failures = await ifOpenFailures(manager)

    for failure in failures {
      #expect(failure is NaviaClosedError, "got \(String(describing: failure))")
    }
    #expect(navia.callNames.isEmpty)
    #expect(navia.constructedCount == constructedBefore)
    #expect(await manager.isInitialized() == false)
  }

  @Test("the IfOpen operations on an open manager call Navia off the main thread")
  func ifOpenOnOpenManager() async throws {
    let manager = try await initializedManager()

    #expect(
      try await manager.packRoutedIfOpen(
        NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
        == RoutedFrame(frame: NaviaFixture.packed, ackId: NaviaFixture.ackId))
    #expect(
      try await manager.packDirectIfOpen(
        NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.mediatorDID)
        == NaviaFixture.packed)
    #expect(try await manager.unpackMessageIfOpen(NaviaFixture.packed) == NaviaFixture.unpacked)
    #expect(
      try await manager.getIfOpen(category: NaviaFixture.category, key: NaviaFixture.key)
        == NaviaFixture.storedValue)
    try await manager.insertIfOpen(
      category: NaviaFixture.category, key: NaviaFixture.key, value: NaviaFixture.storedValue)
    try await manager.updateIfOpen(
      category: NaviaFixture.category, key: NaviaFixture.key, value: NaviaFixture.storedValue)
    try await manager.removeIfOpen(category: NaviaFixture.category, key: NaviaFixture.key)

    #expect(
      navia.callNames == [
        "packRouted", "packDirect", "unpack", "get", "insert", "update", "remove",
      ])
    expectThreading()
    #expect(navia.constructedCount == 1)
    #expect(
      navia.packedMessages.map(\.body) == ["hi", "hi"], "an IfOpen pack built another message")
  }

  // MARK: Deleting the keys of a DID

  @Test("removeDidKeysIfOpen removes both keys of the DID from the secret category")
  func removeDidKeys() async throws {
    let manager = try await initializedManager()

    try await manager.removeDidKeysIfOpen(NaviaFixture.ownDID)

    #expect(
      navia.calls.map(\.args) == [
        ["secret", "\(NaviaFixture.ownDID)#key-1"], ["secret", "\(NaviaFixture.ownDID)#key-2"],
      ])
    #expect(navia.callNames == ["remove", "remove"])
    expectThreading()
  }

  @Test("removeDidKeysIfOpen counts a key that is already gone as removed")
  func removeDidKeysAlreadyGone() async throws {
    // Given - a deletion a crash cut off after the first key: Askar no longer holds it
    let manager = try await initializedManager()
    navia.setBehaviour("remove") { callNumber in
      if callNumber == 1 {
        throw DidCommError.DatabaseError(message: "Invalid state: Entry not found")
      }
    }

    // When
    let failure = await failureOf { try await manager.removeDidKeysIfOpen(NaviaFixture.ownDID) }

    // Then - nothing reaches the caller, and the second key is removed too
    #expect(failure == nil)
    #expect(navia.callNames == ["remove", "remove"])
  }

  @Test(
    "removeDidKeysIfOpen counts only a DatabaseError saying not found, in any case, as removed",
    arguments: [
      (DidCommError.DatabaseError(message: "Invalid state: Entry NOT FOUND"), true),
      (DidCommError.DatabaseError(message: "Not Found"), true),
      (DidCommError.GeneralError(message: "Invalid state: Entry not found"), false),
      (DidCommError.ValidationError(message: "not found"), false),
      // A Greek omicron, which no case folding of Kotlin's turns into an o
      (DidCommError.DatabaseError(message: "Entry n\u{3BF}t found"), false),
      (DidCommError.DatabaseError(message: "notfound"), false),
    ])
  func removeDidKeysNotFoundBoundary(failure: DidCommError, countsAsRemoved: Bool) async throws {
    let manager = try await initializedManager()
    navia.setBehaviour("remove") { callNumber in
      if callNumber == 1 { throw failure }
    }

    let thrown = await failureOf { try await manager.removeDidKeysIfOpen(NaviaFixture.ownDID) }

    if countsAsRemoved {
      #expect(thrown == nil)
      #expect(navia.callNames == ["remove", "remove"])
    } else {
      #expect(thrown as? DidCommError == failure)
      #expect(navia.callNames == ["remove"])
    }
  }

  @Test("removeDidKeysIfOpen passes any other store failure to the caller and stops")
  func removeDidKeysOtherFailure() async throws {
    let manager = try await initializedManager()
    let original = DidCommError.DatabaseError(message: "Database error: locked")
    navia.setBehaviour("remove") { _ in throw original }

    let failure = await failureOf { try await manager.removeDidKeysIfOpen(NaviaFixture.ownDID) }

    #expect(failure as? DidCommError == original)
    #expect(navia.callNames == ["remove"])
  }

  @Test("removeDidKeysIfOpen on a cold or closed manager throws NaviaClosedError and opens nothing")
  func removeDidKeysClosed() async throws {
    let cold = manager()
    #expect(
      await failureOf { try await cold.removeDidKeysIfOpen(NaviaFixture.ownDID) }
        is NaviaClosedError)
    #expect(navia.constructedCount == 0)

    let closed = try await initializedManager()
    await closed.close()
    navia.clearCalls()
    #expect(
      await failureOf { try await closed.removeDidKeysIfOpen(NaviaFixture.ownDID) }
        is NaviaClosedError)
    #expect(navia.callNames.isEmpty)
    #expect(await closed.isInitialized() == false)
  }

  @Test("a call in flight when close runs finishes on its instance, released once it returns")
  func callInFlightDuringClose() async throws {
    // Given - the app lock closes Navia while an unpack is inside it
    let manager = try await initializedManager()
    let gate = TestGate()
    navia.setBehaviour("unpack", parked(at: gate))
    let caller = Task { try await manager.unpackMessageIfOpen(NaviaFixture.packed) }
    #expect(await waitUntil { navia.callNames == ["unpack"] }, "the unpack never reached Navia")

    // When
    await manager.close()

    // Then - Navia is closed, but the call keeps its instance until it returns
    #expect(await manager.isInitialized() == false)
    #expect(navia.callNames == ["unpack"])
    gate.open()
    #expect(try await caller.value == NaviaFixture.unpacked)
    #expect(await waitUntil { navia.callNames == ["unpack", FakeNavia.release] })
    expectThreading()
    #expect(navia.liveCount == 0)
  }

  @Test("a close that overtakes the call that opened Navia releases it on the manager's queue")
  func closeDuringTheCallThatOpens() async throws {
    // Given - a lazy read opens Navia itself, and is inside it
    let manager = manager()
    let gate = TestGate()
    navia.setBehaviour("get", parked(at: gate))
    let caller = Task { try await manager.get(category: "c", key: "k") }
    #expect(await waitUntil { navia.callNames.last == "get" }, "the read never reached Navia")

    // When
    await manager.close()
    gate.open()
    _ = try await caller.value

    // Then
    #expect(await waitUntil { navia.callNames.last == FakeNavia.release })
    expectThreading()
    #expect(navia.liveCount == 0)
  }
}
