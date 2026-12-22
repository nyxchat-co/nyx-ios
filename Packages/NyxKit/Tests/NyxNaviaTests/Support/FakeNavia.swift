import Darwin
import Dispatch
import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import os

@testable import NyxNavia

/// The stand-in for the Navia instances a `NaviaManager` builds: nyx-android's
/// `mockConstruction(DidComInterface)` with its recording default answer.
///
/// `factory` builds a `FakeNaviaInterface` in place of the binding's. Every construction, every
/// call into an instance and every release of one is recorded in order, with whether it ran on `queue`, the queue the test hands the
/// manager, and whether it ran on the main thread. A call returns a canned result, or runs the
/// behaviour a test set for its method first.
///
/// The harness keeps no strong reference to an instance, so an instance's release is the
/// manager's (or a call's) dropping of its last one.
final class FakeNavia: Sendable {
  /// One construction, call, release or derivation; `args` are a call's arguments.
  struct Call: Sendable, Hashable {
    let name: String
    let onQueue: Bool
    let onMain: Bool
    let args: [String]
  }

  /// What a test runs in a call to a method, given how many calls that method has had so far,
  /// this one included.
  typealias Behaviour = @Sendable (_ callNumber: Int) async throws -> Void

  static let constructor = "<init>"
  static let release = "release"

  /// The queue the tests hand the manager.
  let queue = DispatchSerialQueue(label: "NyxNaviaTests.navia")

  private struct Instance: Sendable {
    weak var instance: FakeNaviaInterface?
  }

  private struct State: Sendable {
    var calls: [Call] = []
    var callCounts: [String: Int] = [:]
    var behaviours: [String: Behaviour] = [:]
    var seedsSeenByOpen: [[UInt8]] = []
    var packedMessages: [OutgoingDIDCommMessage] = []
    var instances: [Instance] = []
    var onConstruct: (@Sendable () -> Void)?
    var batch: [(key: String, value: String)] = [(NaviaFixture.key, NaviaFixture.storedValue)]
    var exported: [NaviaRawEntry] = []
    var imported: [NaviaRawEntry] = []
    var routedServiceEndpoint = NaviaFixture.serviceEndpoint
    var registry: [String: String] = [:]
    var mailboxRegistry: [String: String] = [:]
    var registryReads = 0
    var registryFailure = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let queueKey = DispatchSpecificKey<Bool>()

  init() {
    queue.setSpecific(key: queueKey, value: true)
  }

  // MARK: The manager's side

  /// Builds the instances in place of `NaviaManager.bindingFactory`.
  var factory: NaviaManager.InterfaceFactory {
    { [self] path in
      record(Self.constructor, args: [path])
      state.withLock { $0.onConstruct }?()
      let instance = FakeNaviaInterface(navia: self)
      state.withLock { $0.instances.append(Instance(instance: instance)) }
      return instance
    }
  }

  // MARK: What the test sets

  /// Runs `behaviour` in every later call to `method`, before its canned result; nil removes it.
  func setBehaviour(_ method: String, _ behaviour: Behaviour?) {
    state.withLock { $0.behaviours[method] = behaviour }
  }

  /// Runs `action` in every later construction, after it is recorded.
  func onConstruct(_ action: (@Sendable () -> Void)?) {
    state.withLock { $0.onConstruct = action }
  }

  /// What every later `getBatch` returns.
  func setBatch(_ pairs: [(key: String, value: String)]) {
    state.withLock { $0.batch = pairs }
  }

  // MARK: What the test reads

  /// Everything recorded so far, oldest first.
  var calls: [Call] { state.withLock { $0.calls } }

  /// The names of `calls`.
  var callNames: [String] { calls.map(\.name) }

  /// How many instances were built.
  var constructedCount: Int { state.withLock { $0.instances.count } }

  /// How many instances built are still alive.
  var liveCount: Int { state.withLock { $0.instances.filter { $0.instance != nil }.count } }

  /// A copy of the seed each `open` got, taken while the call ran.
  var seedsSeenByOpen: [[UInt8]] { state.withLock { $0.seedsSeenByOpen } }

  /// The message of each `pack`, oldest first.
  var packedMessages: [OutgoingDIDCommMessage] { state.withLock { $0.packedMessages } }

  /// Forgets what was recorded, as Android's `calls.clear()`.
  /// The whistle registry the fake serves in place of the store: key to value.
  var registry: [String: String] { state.withLock { $0.registry } }

  /// The mailbox registry the fake serves in place of the store: key to value.
  var mailboxRegistry: [String: String] { state.withLock { $0.mailboxRegistry } }

  /// How many times the registry was read from the store.
  var registryReads: Int { state.withLock { $0.registryReads } }

  /// Makes every read of the registry fail, as a store that cannot answer.
  func failRegistryReads(_ fail: Bool = true) {
    state.withLock { $0.registryFailure = fail }
  }

  fileprivate func registryRead(_ category: String, _ name: String) throws -> String {
    try state.withLock { state in
      if category == NaviaManager.whistleAccountsCategory { state.registryReads += 1 }
      if state.registryFailure { throw DidCommError.DatabaseError(message: "registry unreadable") }
      return
        (category == NaviaManager.whistleAccountsCategory
        ? state.registry[name] : state.mailboxRegistry[name]) ?? ""
    }
  }

  fileprivate func registryWrite(_ category: String, _ name: String, _ value: String) {
    state.withLock { state in
      if category == NaviaManager.whistleAccountsCategory {
        state.registry[name] = value
      } else {
        state.mailboxRegistry[name] = value
      }
    }
  }

  fileprivate static func isRegistry(_ category: String) -> Bool {
    category == NaviaManager.whistleAccountsCategory
      || category == NaviaManager.mailboxAccountsCategory
  }

  func clearCalls() {
    state.withLock { $0.calls = [] }
  }

  /// Whether the current thread runs work of `queue`.
  var isOnQueue: Bool { DispatchQueue.getSpecific(key: queueKey) == true }

  // MARK: The instances' side

  /// Records `name` as a call made on the current thread.
  func record(_ name: String, args: [String] = []) {
    let call = Call(name: name, onQueue: isOnQueue, onMain: pthread_main_np() != 0, args: args)
    state.withLock { $0.calls.append(call) }
  }

  fileprivate func recordSeed(_ seed: [UInt8]) {
    state.withLock { $0.seedsSeenByOpen.append(seed) }
  }

  fileprivate func recordPack(_ message: OutgoingDIDCommMessage) {
    state.withLock { $0.packedMessages.append(message) }
  }

  /// Records a call to `method` and runs its behaviour.
  fileprivate func call(_ method: String, args: [String]) async throws {
    record(method, args: args)
    let (behaviour, number) = state.withLock { state -> (Behaviour?, Int) in
      state.callCounts[method, default: 0] += 1
      return (state.behaviours[method], state.callCounts[method, default: 0])
    }
    try await behaviour?(number)
  }

  fileprivate var batch: [(key: String, value: String)] { state.withLock { $0.batch } }

  /// What `exportEntries` answers: the entries a test sets.
  var exported: [NaviaRawEntry] {
    get { state.withLock { $0.exported } }
    set { state.withLock { $0.exported = newValue } }
  }

  /// The service endpoint every `packRouted` reports for the recipient's DID document.
  var routedServiceEndpoint: String {
    get { state.withLock { $0.routedServiceEndpoint } }
    set { state.withLock { $0.routedServiceEndpoint = newValue } }
  }

  /// The entries every `importEntries` call was given, in order.
  var imported: [NaviaRawEntry] { state.withLock { $0.imported } }

  fileprivate func record(imported entries: [NaviaRawEntry]) {
    state.withLock { $0.imported += entries }
  }
}

/// One Navia instance of `FakeNavia`: records each call there and answers with the canned results
/// of nyx-android's `NaviaManagerTest`.
final class FakeNaviaInterface: NaviaInterface {
  private let navia: FakeNavia

  fileprivate init(navia: FakeNavia) {
    self.navia = navia
  }

  deinit {
    navia.record(FakeNavia.release)
  }

  func open(path: String, seed: Data) async throws {
    navia.recordSeed([UInt8](seed))
    try await navia.call("open", args: [path])
  }

  func generateDid(uri: String, routingKeys: [String]) async throws -> String {
    try await navia.call("generateDid", args: [uri] + routingKeys)
    return NaviaFixture.generatedDID
  }

  func callToken(ownDid: String, peerDid: String) async throws -> Data {
    try await navia.call("callToken", args: [ownDid, peerDid])
    return Data(repeating: 1, count: 32)
  }

  func callVerifier(ownDid: String, peerDid: String) async throws -> Data {
    try await navia.call("callVerifier", args: [ownDid, peerDid])
    return Data(repeating: 2, count: 32)
  }

  func verifyDeviceList(blob: Data, expectedRoot: String) async throws -> VerifiedDevices {
    try await navia.call("verifyDeviceList", args: [expectedRoot])
    return VerifiedDevices(version: 1, rootDid: expectedRoot, devices: [], tag: "")
  }

  func packDirect(_ message: OutgoingDIDCommMessage, from: String, to: String) async throws
    -> String
  {
    navia.recordPack(message)
    try await navia.call("packDirect", args: [from, to])
    return NaviaFixture.packed
  }

  func packRouted(_ message: OutgoingDIDCommMessage, from: String, to: String) async throws
    -> NaviaPackedFrame
  {
    navia.recordPack(message)
    try await navia.call("packRouted", args: [from, to])
    return NaviaPackedFrame(
      frame: NaviaFixture.packed, ackId: NaviaFixture.ackId,
      serviceEndpoint: navia.routedServiceEndpoint)
  }

  func unpack(_ packed: String) async throws -> NyxDomain.UnpackedMessage {
    try await navia.call("unpack", args: [packed])
    return NaviaFixture.unpacked
  }

  func insert(category: String, name: String, value: String) async throws {
    if FakeNavia.isRegistry(category) { return navia.registryWrite(category, name, value) }
    try await navia.call("insert", args: [category, name, value])
  }

  func get(category: String, name: String) async throws -> String {
    if FakeNavia.isRegistry(category) { return try navia.registryRead(category, name) }
    try await navia.call("get", args: [category, name])
    return NaviaFixture.storedValue
  }

  func update(category: String, name: String, value: String) async throws {
    if FakeNavia.isRegistry(category) { return navia.registryWrite(category, name, value) }
    try await navia.call("update", args: [category, name, value])
  }

  func remove(category: String, name: String) async throws {
    try await navia.call("remove", args: [category, name])
  }

  func insertBatch(category: String, items: [(key: String, value: String)]) async throws {
    try await navia.call("insertBatch", args: [category] + items.flatMap { [$0.key, $0.value] })
  }

  func getBatch(category: String, keys: [String]) async throws -> [(key: String, value: String)] {
    try await navia.call("getBatch", args: [category] + keys)
    return navia.batch
  }

  func exportEntries(category: String) async throws -> [NaviaRawEntry] {
    try await navia.call("exportEntries", args: [category])
    return navia.exported
  }

  func importEntries(category: String, entries: [NaviaRawEntry]) async throws {
    try await navia.call("importEntries", args: [category] + entries.map(\.key))
    navia.record(imported: entries)
  }
}

/// The values of nyx-android's `NaviaManagerTest` and repository tests.
enum NaviaFixture {
  static let ownDID = "did:peer:2.own"
  static let peerDID = "did:peer:2.peer"
  static let mediatorDID = "did:peer:2.mediator"
  static let serviceEndpoint = "https://mediator.example/didcomm"
  static let routingKey = "did:key:routing#key-1"
  static let generatedDID = "did:peer:2.generated"
  static let plaintext =
    #"{"id":"m-1","type":"https://didcomm.org/basicmessage/2.0/message","body":"hi"}"#
  static let packed = #"{"protected":"packed"}"#
  static let ackId = "forward-1"
  static let category = "contacts"
  static let key = "k-1"
  static let storedValue = "stored"

  /// The seed the test gate holds: 1 to 32.
  static let seed: [UInt8] = (1...32).map(UInt8.init)

  static let unpacked = NyxDomain.UnpackedMessage(
    id: "m-1", msgType: "https://didcomm.org/basicmessage/2.0/message", body: "hi",
    from: peerDID, to: [ownDID], createdTime: 1_700_000_000, expiresTime: 1_700_086_400)

  /// The mediator origin of the test manager: `serviceEndpoint`'s.
  static let mediatorOrigin = MediatorOriginConfig(origin: "https://mediator.example")
}

/// A behaviour that waits until `gate` opens and cannot be cancelled meanwhile, as a call into the
/// real binding cannot.
func parked(at gate: TestGate) -> FakeNavia.Behaviour {
  { _ in await Task { try? await gate.wait() }.value }
}

/// What `body` threw, or nil when it returned; `body` runs on the caller's actor.
func failureOf(
  isolation: isolated (any Actor)? = #isolation,
  _ body: () async throws -> Void
) async -> (any Error)? {
  do {
    try await body()
    return nil
  } catch {
    return error
  }
}

/// The error of `result`, or nil when it is not one.
func appError<Value>(_ result: AppResult<Value>) -> AppError? {
  if case .error(let error) = result { error } else { nil }
}

/// Whether every byte `secret` holds is zero.
func isWiped(_ secret: SecretBytes) -> Bool {
  secret.withUnsafeBytes { $0.allSatisfy { $0 == 0 } }
}
