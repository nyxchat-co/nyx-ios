import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation

/// The calls `NaviaManager` makes on a Navia instance: the methods of the UniFFI class
/// `DidComInterface` it uses, over values that are `Sendable`. `NaviaBinding` is the real one; the
/// tests put a fake in its place where nyx-android's `NaviaManagerTest` mocks the class.
///
/// An instance is released, not destroyed: the Swift bindings have no `destroy()`, and the Rust
/// object goes when its last reference does.
///
/// Every member throws what the binding throws: `DidCommError` for a failure in Navia.
protocol NaviaInterface: AnyObject, Sendable {
  /// Opens the Askar store at `path` with the key Askar derives from `seed`.
  func open(path: String, seed: Data) async throws

  func generateDid(uri: String, routingKeys: [String]) async throws -> String

  /// Packs `message` from `from` for `to`, a party the app talks to directly (the mediator), as one
  /// authcrypted frame with no forward. Navia sets the time fields.
  func packDirect(_ message: OutgoingDIDCommMessage, from: String, to: String) async throws
    -> String

  /// The 32-byte token that rings `peerDid` from `ownDid`.
  func callToken(ownDid: String, peerDid: String) async throws -> Data

  /// The 32-byte verifier of the token that rings `ownDid` from `peerDid`.
  func callVerifier(ownDid: String, peerDid: String) async throws -> Data

  /// Checks the signed device list `blob` against the key of `expectedRoot`.
  func verifyDeviceList(blob: Data, expectedRoot: String) async throws -> VerifiedDevices

  /// The list of `rootDid` at `version` naming `devices`, signed with the root's key.
  func signDeviceList(rootDid: String, version: UInt32, devices: [ListedDevice]) async throws
    -> Data

  /// The closing of `did` (navia's `docs/protocol.md`, 5.15), signed with its `#key-1`.
  func signDidClosing(did: String) async throws -> Data

  /// The DID that `blob` closes, once its signature verifies.
  func verifyDidClosing(blob: Data) async throws -> String

  /// Packs `message` from `from` for the peer `to` as a sealed-sender forward for the peer's
  /// mediator: anoncrypted to the routing key in the peer's DID document, with the id the
  /// mediator's ACK or NACK names, and the service endpoint it is to be delivered to.
  func packRouted(_ message: OutgoingDIDCommMessage, from: String, to: String) async throws
    -> NaviaPackedFrame

  /// Unpacks `packed`, returning it only with its sender proven and its times current.
  func unpack(_ packed: String) async throws -> NyxDomain.UnpackedMessage

  func insert(category: String, name: String, value: String) async throws

  /// The value under `category` and `name`; empty text when the store holds none.
  func get(category: String, name: String) async throws -> String

  func update(category: String, name: String, value: String) async throws

  func remove(category: String, name: String) async throws

  func insertBatch(category: String, items: [(key: String, value: String)]) async throws

  /// The values of `keys` that the store holds, in the order of `keys`.
  func getBatch(category: String, keys: [String]) async throws -> [(key: String, value: String)]

  /// Every entry of `category`, as the store holds it: the key and the raw value bytes.
  func exportEntries(category: String) async throws -> [NaviaRawEntry]

  /// Writes `entries` into `category` as they are, bytes untouched. Not atomic, and it fails on a
  /// key that already exists.
  func importEntries(category: String, entries: [NaviaRawEntry]) async throws
}

/// An entry of Navia's store as it is held, with its value as raw bytes: the bindings' `RawEntry`,
/// over a value that is `Sendable`. The values of some categories are secrets (a DID's private
/// keys), so no description of an entry shows its value, and the value is an array that its owner
/// drops with no promise that the bytes are wiped.
public struct NaviaRawEntry: Sendable, Equatable, CustomStringConvertible {
  public var key: String
  public var value: [UInt8]

  public init(key: String, value: [UInt8]) {
    self.key = key
    self.value = value
  }

  public var description: String { "NaviaRawEntry(\(value.count) bytes)" }

  /// Zeroes the value in place. An entry whose array is shared with another holder wipes a copy
  /// (`[UInt8].wipeBytes()`): wipe the holder that lives longest.
  public mutating func wipe() {
    value.wipeBytes()
  }
}

/// A frame `NaviaInterface.packRouted(_:from:to:)` packed: the bindings' `PackedFrame`, over values
/// that are `Sendable`. The frame is ciphertext addressed to a peer and the service endpoint a peer's
/// metadata, so no description of either leaves the size of the frame.
struct NaviaPackedFrame: Sendable, Hashable, CustomStringConvertible {
  var frame: String
  var ackId: String
  var serviceEndpoint: String

  var description: String { "NaviaPackedFrame(frameLength=\(frame.utf16.count))" }
}

/// A device list whose signature verified under its root's key: the bindings'
/// `VerifiedDeviceList`, over values that are `Sendable`. `tag` is the `dl` of a message that used
/// the list, base64url.
public struct VerifiedDevices: Sendable, Hashable {
  public var version: UInt32
  public var rootDid: String
  public var devices: [ListedDevice]
  public var tag: String

  public init(version: UInt32, rootDid: String, devices: [ListedDevice], tag: String) {
    self.version = version
    self.rootDid = rootDid
    self.devices = devices
    self.tag = tag
  }
}

/// A linked device of `VerifiedDevices`: its DID and ratchet identity key.
public struct ListedDevice: Sendable, Hashable {
  public var did: String
  public var ik: Data

  public init(did: String, ik: Data) {
    self.did = did
    self.ik = ik
  }
}

/// The message `NaviaInterface.packDirect` and `packRouted` pack: the fields of Navia's
/// `DidCommMessage` that a pack reads.
struct OutgoingDIDCommMessage: Sendable, Hashable {
  var id: String
  var msgType: String
  var body: String
  var from: String?
  var to: [String]

  /// Seconds since the epoch to stamp on a `packDirect` frame in place of the device clock; nil
  /// stamps now. A routed pack ignores it.
  var createdTime: UInt64?
}

/// The real Navia instance: a `DidComInterface` of the bindings in `Packages/NaviaBindings`.
///
/// `@unchecked Sendable`, which the generated class does not declare: UniFFI exports a Rust object
/// only when it is `Send + Sync`, the Swift class holds nothing but an immutable pointer to it, and
/// every call hands the library a clone of that pointer for the call's length. So the instance may
/// be called from several threads at once, which is what this conformance claims and all it
/// claims. Its release, the Rust object's drop, frees Navia's own tokio runtime and waits for that
/// runtime's threads: it runs wherever the last reference goes, which `NaviaManager` keeps on its
/// queue.
final class NaviaBinding: NaviaInterface, @unchecked Sendable {
  private let interface: DidComInterface

  /// A new instance for the store at `path`. It loads nothing from the store until
  /// `open(path:seed:)`, but builds Navia's runtime and its threads, which blocks.
  init(path: String) {
    interface = DidComInterface(path: path)
  }

  func open(path: String, seed: Data) async throws {
    try await named { try await interface.open(path: path, seed: seed) }
  }

  func generateDid(uri: String, routingKeys: [String]) async throws -> String {
    try await named { try await interface.generateDid(uri: uri, routingKeys: routingKeys) }
  }

  func packDirect(_ message: OutgoingDIDCommMessage, from: String, to: String) async throws
    -> String
  {
    let didCommMessage = Self.bindingMessage(message)
    return try await named {
      try await interface.packDirect(msg: didCommMessage, from: from, to: to)
    }
  }

  func callToken(ownDid: String, peerDid: String) async throws -> Data {
    try await named { try await interface.callToken(ownDid: ownDid, peerDid: peerDid) }
  }

  func callVerifier(ownDid: String, peerDid: String) async throws -> Data {
    try await named { try await interface.callVerifier(ownDid: ownDid, peerDid: peerDid) }
  }

  func signDeviceList(rootDid: String, version: UInt32, devices: [ListedDevice]) async throws
    -> Data
  {
    try await named {
      try await interface.signDeviceList(
        rootDid: rootDid, version: version,
        devices: devices.map { LinkedDevice(did: $0.did, ik: $0.ik) })
    }
  }

  func signDidClosing(did: String) async throws -> Data {
    try await named { try await interface.signDidClosing(did: did) }
  }

  func verifyDidClosing(blob: Data) async throws -> String {
    try await named { try await interface.verifyDidClosing(blob: blob) }
  }

  /// The `dl` tag of the signed list `blob`: pure, it opens nothing.
  static func deviceListTag(_ blob: Data) throws -> String {
    do {
      return try Navia.deviceListTag(blob: blob)
    } catch {
      throw mapped(error)
    }
  }

  func verifyDeviceList(blob: Data, expectedRoot: String) async throws -> VerifiedDevices {
    let verified = try await named {
      try await interface.verifyDeviceList(blob: blob, expectedRoot: expectedRoot)
    }
    return VerifiedDevices(
      version: verified.version, rootDid: verified.rootDid,
      devices: verified.devices.map { ListedDevice(did: $0.did, ik: $0.ik) }, tag: verified.tag)
  }

  func packRouted(_ message: OutgoingDIDCommMessage, from: String, to: String) async throws
    -> NaviaPackedFrame
  {
    let didCommMessage = Self.bindingMessage(message)
    let packed = try await named {
      try await interface.packRouted(msg: didCommMessage, from: from, to: to)
    }
    return NaviaPackedFrame(
      frame: packed.frame, ackId: packed.ackId, serviceEndpoint: packed.serviceEndpoint)
  }

  func unpack(_ packed: String) async throws -> NyxDomain.UnpackedMessage {
    let message = try await named { try await interface.unpack(msg: packed) }
    return NyxDomain.UnpackedMessage(
      id: message.id, msgType: message.msgType, body: message.body, from: message.from,
      to: message.to, createdTime: message.createdTime, expiresTime: message.expiresTime)
  }

  private static func bindingMessage(_ message: OutgoingDIDCommMessage) -> DidCommMessage {
    DidCommMessage(
      id: message.id, msgType: message.msgType, body: message.body, from: message.from,
      to: message.to, createdTime: message.createdTime)
  }

  func insert(category: String, name: String, value: String) async throws {
    try await named { try await interface.insert(category: category, name: name, value: value) }
  }

  func get(category: String, name: String) async throws -> String {
    try await named { try await interface.get(category: category, name: name) }
  }

  func update(category: String, name: String, value: String) async throws {
    try await named { try await interface.update(category: category, name: name, value: value) }
  }

  func remove(category: String, name: String) async throws {
    try await named { try await interface.remove(category: category, name: name) }
  }

  func insertBatch(category: String, items: [(key: String, value: String)]) async throws {
    let keyValues = items.map { KeyValue(key: $0.key, value: $0.value, metadata: nil) }
    try await named { try await interface.insertBatch(category: category, items: keyValues) }
  }

  func getBatch(category: String, keys: [String]) async throws -> [(key: String, value: String)] {
    try await named { try await interface.getBatch(category: category, keys: keys) }
      .map { ($0.key, $0.value) }
  }

  func exportEntries(category: String) async throws -> [NaviaRawEntry] {
    var entries = try await named { try await interface.exportEntries(category: category) }
    // The bindings' values are wiped where they are held: a copy of a `Data` made to be zeroed
    // would leave the original's bytes as they were. The array that goes on is the caller's.
    defer { Self.wipe(&entries) }
    return entries.map { NaviaRawEntry(key: $0.key, value: Array($0.value)) }
  }

  /// Zeroes the bytes of every value of `entries` in place, through `memset_s`, which the compiler
  /// may not drop. The values are held by `entries` alone, so the writes reach their buffers.
  static func wipe(_ entries: inout [RawEntry]) {
    for index in entries.indices {
      entries[index].value.withUnsafeMutableBytes { bytes in
        if let base = bytes.baseAddress { _ = memset_s(base, bytes.count, 0, bytes.count) }
      }
    }
  }

  func importEntries(category: String, entries: [NaviaRawEntry]) async throws {
    var raw = entries.map { RawEntry(key: $0.key, value: Data($0.value)) }
    defer { Self.wipe(&raw) }
    try await named { [raw] in try await interface.importEntries(category: category, entries: raw) }
  }

  /// Runs a call of the bindings, naming every failure that is not Navia's own: a `DidCommError` is
  /// Navia's and goes on as it is, and a cancellation is the caller's. Anything else, a Rust panic
  /// (the bindings' `UniffiInternalError.rustPanic`) among it, carries text of Rust's, which can
  /// quote a DID, a key or a path, and leaves as its type's name alone (`NaviaFailureName`).
  private func named<Value>(_ call: () async throws -> Value) async throws -> Value {
    do {
      return try await call()
    } catch {
      throw Self.mapped(error)
    }
  }

  /// `error` as the layers above may carry it.
  static func mapped(_ error: any Error) -> any Error {
    if error is DidCommError || error is CancellationError { return error }
    return NaviaFailureName(name: String(describing: type(of: error)))
  }
}

/// A failure of the bindings that is not a `DidCommError`, written by the name of its type
/// (`NameOnlyError`): the bindings' internal errors carry Rust's text, a panic's message among
/// them.
struct NaviaFailureName: NameOnlyError, Sendable, Hashable {
  let name: String

  var failureName: String { name }
}

extension NaviaInterface {
  /// A Navia that cannot sign a list: only the real instance can, and a fake that does not model
  /// the main device refuses.
  func signDeviceList(rootDid: String, version: UInt32, devices: [ListedDevice]) async throws
    -> Data
  {
    throw NaviaFailureName(name: "SignDeviceListUnavailable")
  }

  /// A fake that models no DID keys has no closing to sign or read.
  func signDidClosing(did: String) async throws -> Data {
    throw NaviaFailureName(name: "DidClosingUnavailable")
  }

  func verifyDidClosing(blob: Data) async throws -> String {
    throw NaviaFailureName(name: "DidClosingUnavailable")
  }
}
