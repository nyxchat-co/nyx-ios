import Foundation
import NyxDomain
import NyxProtocol
import NyxTestSupport
import os

@testable import NyxNavia

/// The store a message handler reads in the session-close tests: a real `NaviaManager` on the
/// session's `KeyGate`, over instances that answer every read with `storedValue` and every other
/// call with nothing, as nyx-android's `mockConstruction(DidComInterface)` with its default answer
/// does. `constructions` counts the instances the manager built.
final class HandlerNavia: Sendable {
  /// What an instance answers every read with.
  static let storedValue = "stored-record"

  let manager: NaviaManager
  private let built: OSAllocatedUnfairLock<Int>
  private let folder = TemporaryFolder("HandlerNavia")

  /// A manager behind `keyGate`, whose seed it reads.
  init(keyGate: KeyGate) {
    let built = OSAllocatedUnfairLock(initialState: 0)
    self.built = built
    manager = NaviaManager(
      keyGate: keyGate, mediatorOrigin: MediatorOriginConfig(origin: "https://mediator.example"),
      storage: NaviaStorage(directory: folder.url),
      makeInterface: { _ in
        built.withLock { $0 += 1 }
        return StoredValueInterface()
      })
  }

  /// How many instances the manager built.
  var constructions: Int { built.withLock { $0 } }
}

/// A Navia instance that answers every read with `HandlerNavia.storedValue`.
private final class StoredValueInterface: NaviaInterface {
  func open(path: String, seed: Data) async throws {}

  func generateDid(uri: String, routingKeys: [String]) async throws -> String { "" }

  func callToken(ownDid: String, peerDid: String) async throws -> Data { Data() }

  func callVerifier(ownDid: String, peerDid: String) async throws -> Data { Data() }

  func verifyDeviceList(blob: Data, expectedRoot: String) async throws -> VerifiedDevices {
    VerifiedDevices(version: 0, rootDid: expectedRoot, devices: [], tag: "")
  }

  func packDirect(_ message: OutgoingDIDCommMessage, from: String, to: String) async throws
    -> String
  {
    ""
  }

  func packRouted(_ message: OutgoingDIDCommMessage, from: String, to: String) async throws
    -> NaviaPackedFrame
  {
    NaviaPackedFrame(frame: "", ackId: "", serviceEndpoint: "")
  }

  func unpack(_ packed: String) async throws -> NyxDomain.UnpackedMessage {
    throw TestFailure("no frame to unpack")
  }

  func insert(category: String, name: String, value: String) async throws {}

  func get(category: String, name: String) async throws -> String { HandlerNavia.storedValue }

  func update(category: String, name: String, value: String) async throws {}

  func remove(category: String, name: String) async throws {}

  func insertBatch(category: String, items: [(key: String, value: String)]) async throws {}

  func getBatch(category: String, keys: [String]) async throws -> [(key: String, value: String)] {
    []
  }

  func exportEntries(category: String) async throws -> [NaviaRawEntry] { [] }

  func importEntries(category: String, entries: [NaviaRawEntry]) async throws {}
}
