import Dispatch
import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import NyxProtocol

/// Navia, the DIDComm library, and its encrypted store: the port of nyx-android's
/// `data/navia/NaviaManager.kt`. It opens the store with the seed the `KeyGate` holds, one of the
/// two data keys of the key vault, and it is the one owner of the Navia instance: DID generation, packing and
/// unpacking, and the store's key-value entries all go through it.
///
/// Threading: the actor runs on a serial dispatch queue of its own (`unownedExecutor`), so what
/// blocks runs there, never on the caller's thread (Main included) or on Swift's cooperative
/// pool: building a Navia instance (its native runtime and that runtime's threads), deriving the
/// seed (the Keychain and the Secure Enclave), preparing the store's directory, and releasing an
/// instance, which waits for its runtime's threads. The binding's async calls run on Swift's
/// global executor, as every nonisolated async function does; each converts its arguments and
/// waits, without blocking a thread, for a future that Navia's own runtime drives. The actor is
/// reentrant at those waits, so a long unpack holds up neither another call nor a close.
/// Initialization is serialized by a lock held across the open.
///
/// Errors: a `DidCommError` from an operation reaches the caller as it is, which
/// `NaviaRepositoryImpl` maps. A failed `initialize()` throws `NaviaInitializationError`, which
/// names the failure's type and carries neither its text nor the failure, except a refusal of the
/// `KeyGate`, which reaches the caller as its own `KeyGateClosedError`. A `CancellationError` is rethrown as it is. Navia's calls do not stop
/// when their task is cancelled: a task cancelled before an operation starts gets
/// `CancellationError` without a call into Navia, and one cancelled during the call gets it once
/// the call returns, as Kotlin's `withContext` throws on its way out.
///
/// Lifecycle: the operations come in two kinds.
/// - The lazy operations (`generateDid`, `packRouted`, `packDirect`, `insert`, `get`,
///   `update`, `remove`, `insertBatch`, `getBatch`) open Navia on demand, deriving the store key
///   with no user input. They serve the callers that run while the user is signed in: the socket's
///   dial (the AUTH and the mediator-facing DID), the repositories and the message handlers. The
///   open passes the `KeyGate` only between a PIN and the session close, so a lazy operation on a
///   closed Navia outside that span throws `KeyGateClosedError` instead of reopening it; on an
///   open Navia it runs until the session close shuts Navia.
/// - The `IfOpen` operations (`packRoutedIfOpen`, `packDirectIfOpen`, `unpackMessageIfOpen`, `getIfOpen`,
///   `insertIfOpen`, `updateIfOpen`, `removeIfOpen`, `removeDidKeysIfOpen`) serve the socket and
///   background paths that must never reopen Navia behind the app lock: the decode stage's unpack
///   and store probe, the delivery ACK, the liveness probe, the `delivered` receipt a message
///   handler sends and the resume of unconfirmed invite accepts. Each one calls the Navia that is
///   open when it starts and throws `NaviaClosedError` when there is none. They never initialise.
///
/// `close()` drops the manager's reference to the instance. A call that already holds it finishes
/// normally on it, and the instance is released once the last such call returns.
public actor NaviaManager {
  /// The store category navia-messaging keeps every private key in, under the key's id
  /// (`CATEGORY_SECRET`).
  static let secretCategory = "secret"

  /// The ids `generateDid` gives a new DID's two private keys, after the DID and `#`: the Ed25519
  /// signing key first, then the X25519 key agreement key (navia-messaging `generate_did`).
  static let generatedKeyFragments = ["key-1", "key-2"]

  /// The label of the queue the manager runs on.
  static let queueLabel = "com.nyx.nyxchat.navia"

  /// A new Navia instance for the store at a path.
  typealias InterfaceFactory = @Sendable (_ path: String) -> any NaviaInterface

  /// The binding's instances, which the app's manager makes.
  static let bindingFactory: InterfaceFactory = { NaviaBinding(path: $0) }

  private let queue: DispatchSerialQueue
  private let keyGate: KeyGate
  private let mediatorOrigin: MediatorOriginConfig
  private let storage: NaviaStorage
  private let makeInterface: InterfaceFactory
  let log: NyxLog

  /// The ratchet layer every peer pack goes through (`packRouted`, `packRoutedIfOpen`): the
  /// message is encrypted on the pair's Olm session, and the session blob is committed, before
  /// Navia packs the frame. Only the types of `RatchetWire.bareSendTypes` leave without it. A pack
  /// for a pair with no session throws `RatchetNoSessionError`: the caller keeps the message
  /// queued. Nil packs a peer message bare, which only a test does.
  private let ratchet: (any RatchetPacking)?

  /// Held by an initialize across its open, and by a close.
  private let initLock = AsyncLock()

  /// Written under `initLock`, read by every operation.
  private var naviaInterface: (any NaviaInterface)?
  private var initialized = false
  /// Operations under way that found Navia closed as they started.
  private var openingOperations = 0
  /// What a close dropped while there were such, kept so the last of them releases it here.
  private var closedUnderOpening: [any NaviaInterface] = []

  /// The registry's verdict per DID, so a pack does not read the store each time: true for a
  /// whistle account. Dropped when Navia closes, since a store that reopens may be another one.
  var whistleVerdicts: [String: Bool] = [:]

  /// `whistleVerdicts` for the mailbox registry.
  var mailboxVerdicts: [String: Bool] = [:]

  /// The manager of the app's store, `Library/Application Support/navia/navia.db`, opened with the
  /// Navia seed of `keyGate`. A routed pack is handed back only when the recipient's DID document
  /// names `mediatorOrigin`, the origin of this build's mediator (`MediatorEndpoint.originConfig`).
  public init(
    keyGate: KeyGate, mediatorOrigin: MediatorOriginConfig, ratchet: (any RatchetPacking)? = nil
  ) {
    self.init(
      keyGate: keyGate, mediatorOrigin: mediatorOrigin, storage: .applicationSupport,
      ratchet: ratchet)
  }

  init(
    keyGate: KeyGate,
    mediatorOrigin: MediatorOriginConfig,
    storage: NaviaStorage,
    ratchet: (any RatchetPacking)? = nil,
    makeInterface: @escaping InterfaceFactory = bindingFactory,
    queue: DispatchSerialQueue = DispatchSerialQueue(label: queueLabel),
    log: NyxLog = NyxLog(.navia)
  ) {
    self.keyGate = keyGate
    self.mediatorOrigin = mediatorOrigin
    self.storage = storage
    self.ratchet = ratchet
    self.makeInterface = makeInterface
    self.queue = queue
    self.log = log
  }

  deinit {
    // An instance still open goes on the queue too, once the manager is gone: the release holds
    // the one reference left to it, so the instance goes in the queued block even when the block
    // runs before this deinit returns.
    guard naviaInterface != nil else { return }
    let release = InstanceRelease(naviaInterface.take())
    queue.async { release.drop() }
  }

  /// The queue the manager's work runs on.
  public nonisolated var unownedExecutor: UnownedSerialExecutor {
    queue.asUnownedSerialExecutor()
  }

  // MARK: Lifecycle

  /// Opens Navia when it is not open yet; returns at once when it is.
  ///
  /// A closed Navia opens only while the `KeyGate` is open, from a PIN until the session closes.
  /// The gate is checked under the lock, before the store's directory is prepared and before an
  /// instance is built. A session close that lands after that check is caught by the seed read's
  /// own check, which fails the attempt like any other failure.
  ///
  /// The seed copy the gate hands out is wiped once Navia's open returns or throws. An attempt that
  /// fails or is cancelled releases the instance it built, so no native runtime outlives it, and
  /// leaves Navia closed.
  ///
  /// - Throws: `KeyGateClosedError` when Navia is closed and the key gate is closed; never
  ///   wrapped. `CancellationError` when the task is cancelled before it starts, while it waits for
  ///   the lock or while Navia opens; never wrapped. `NaviaInitializationError` for any other
  ///   failure.
  public func initialize() async throws {
    try await withPromptCancellation {
      try await initLock.withLock {
        try await initializeLocked()
      }
    }
  }

  /// The body of `initialize()`, under `initLock`.
  private func initializeLocked() async throws {
    if initialized {
      log.debug("Navia already initialized")
      return
    }

    // Outside the do below, so the refusal reaches the caller as it is.
    try keyGate.requireOpen(.naviaOpen)

    do {
      log.debug("Initializing Navia database")
      let path = try storage.prepare()

      // Until it is published below, this is the only reference to the instance: a failed
      // seed read, a failed open or a cancelled caller releases it here, on the queue.
      let interface = makeInterface(path)

      // The seed is the key material Askar derives the store key from. The open gets the gate's
      // copy of it itself, which is wiped however the open ends; the bindings copy the bytes
      // into buffers of their own as the open starts, out of reach of the wipe, and Navia zeroes
      // its copy once it has derived the key.
      let seed = try keyGate.naviaSeed()
      defer { seed.wipe() }
      try await seed.withUnsafeData { seedData in
        try await interface.open(path: path, seed: seedData)
      }

      // Navia's open does not stop for a cancelled caller, so a caller cancelled meanwhile
      // leaves Navia closed, as an open cancelled on Android does.
      try Task.checkCancellation()

      naviaInterface = interface
      initialized = true
      log.debug("Navia initialized successfully")
    } catch let cancellation as CancellationError {
      // Not an initialization failure: wrapped, it would turn a cancelled caller into a failed
      // one.
      throw cancellation
    } catch let error as DidCommError {
      log.error("Failed to initialize Navia: \(error.caseName)")
      Diag.event(.naviaErr, (.op, Diag.opInit), (.err, Diag.naviaErr(error)))
      throw NaviaInitializationError(failure: error)
    } catch {
      log.error("Unexpected error initializing Navia: \(logName(of: error))")
      throw NaviaInitializationError(failure: error)
    }
  }

  /// Closes Navia: drops the manager's instance and resets the state, after an initialize under
  /// way, so the next lazy operation opens Navia again (behind the key gate).
  ///
  /// A cancelled caller still closes Navia, since the app lock has to: the close runs in a task of
  /// its own, which waits for the lock however its caller fares, and the caller returns once the
  /// close is done.
  public func close() async {
    let closing = Task {
      try await initLock.withLock { closeLocked() }
    }
    _ = await closing.result
  }

  /// The body of `close()`, under `initLock`. Dropping the instance releases it here, on the
  /// queue, unless a call still holds it.
  private func closeLocked() {
    if openingOperations > 0, let naviaInterface { closedUnderOpening.append(naviaInterface) }
    naviaInterface = nil
    initialized = false
    whistleVerdicts.removeAll()
    mailboxVerdicts.removeAll()
    log.debug("Navia closed successfully")
  }

  /// Whether Navia is open.
  public func isInitialized() -> Bool {
    initialized
  }

  // MARK: Lazy operations

  /// Generates a new DID, reachable at `uri`, with `routingKeys` for message forwarding.
  ///
  /// - Returns: The DID.
  /// - Throws: `DidCommError` when generation fails; what opening Navia throws.
  public func generateDid(uri: String, routingKeys: [String] = []) async throws -> String {
    try await withPromptCancellation {
      // Neither the service-endpoint URI nor the resulting DID is logged: both are
      // mediator/identity material that would link this install to a routing endpoint.
      log.debug("Generating DID")
      let did = try await lazyInterface().generateDid(uri: uri, routingKeys: routingKeys)
      log.debug("DID generated successfully")
      return did
    }
  }

  /// Packs `message` for the peer `to` as a sealed-sender forward for the peer's mediator, opening
  /// Navia first when it is closed. The peer's DID document names its mediator: the frame is
  /// anoncrypted to the routing key in it, and the result carries the id the mediator's ACK or
  /// NACK names. The message is built as `outgoingMessage(_:from:to:)` builds it.
  ///
  /// The frame is handed back only when the DID document's service endpoint is this build's own
  /// mediator (`mediatorOrigin`), the one socket the app has. A DID that names another mediator is
  /// refused here, so no caller can put its frame on the own socket; delivery to another mediator
  /// is not built yet.
  ///
  /// - Parameter to: The recipient's DID, not the mediator's.
  /// - Throws: `ForeignMediatorError` when the recipient's mediator is not this build's;
  ///   `DidCommError` when packing fails, `NotRoutable` when the recipient's DID document names no
  ///   mediator; what opening Navia throws.
  public func packRouted(_ message: String, from root: String, to: String) async throws
    -> RoutedFrame
  {
    try await withPromptCancellation {
      // Sender and recipient DIDs stay out of the log: the metadata (who talks to whom) is exactly
      // what a source-protection threat model has to keep secret.
      log.debug("Packing routed message")
      let from = try await senderDid(forRoot: root)
      // Before the ratchet seals: a refused message leaves no session state behind
      try await refuseLinkAccount(from)
      let navia = try await lazyInterface()
      let sealedMessage = try await sealed(message, from: from, to: to)
      let packed: NaviaPackedFrame
      do {
        packed = try await navia.packRouted(sealedMessage, from: from, to: to)
      } catch let error as DidCommError {
        Diag.event(.naviaErr, (.op, Diag.opPack), (.err, Diag.naviaErr(error)))
        throw error
      }
      let routed = try ownMediatorOnly(packed, payTo: to, payFrom: from)
      log.debug("Routed message packed successfully, size: \(routed.frame.utf16.count)")
      return routed
    }
  }

  /// Packs `message` for `to`, a party the app talks to directly, as one authcrypted frame with no
  /// forward, opening Navia first when it is closed. The mediator's frames use it: the AUTH, every
  /// ACK, control and advertise frame, and the liveness probe. Navia sets the time fields.
  ///
  /// - Parameter to: The mediator's DID.
  /// - Throws: `DidCommError` when packing fails; what opening Navia throws.
  public func packDirect(_ message: String, from: String, to: String) async throws -> String {
    try await withPromptCancellation {
      log.debug("Packing direct message")
      // Before the ratchet seals: a refused message leaves no session state behind
      try await refuseLinkAccount(from)
      let navia = try await lazyInterface()
      let packed = try await navia.packDirect(
        Self.outgoingMessage(message, from: from, to: to), from: from, to: to)
      log.debug("Direct message packed successfully, size: \(packed.utf16.count)")
      return packed
    }
  }

  /// Stores `value` under `category` and `key`.
  ///
  /// - Throws: `DidCommError` when storing fails; what opening Navia throws.
  public func insert(category: String, key: String, value: String) async throws {
    try await withPromptCancellation {
      // Only the category (a fixed bucket name) is logged. Keys are caller-supplied identifiers,
      // frequently DIDs, and values are secrets by construction.
      log.debug("Inserting data - category: \(category)")
      try await lazyInterface().insert(category: category, name: key, value: value)
      log.debug("Data inserted successfully")
    }
  }

  /// The value under `category` and `key`: empty text when the store holds none, as Navia answers
  /// a missing entry.
  ///
  /// - Throws: `DidCommError` when the read fails; what opening Navia throws.
  public func get(category: String, key: String) async throws -> String {
    try await withPromptCancellation {
      log.debug("Getting data - category: \(category)")
      let value = try await lazyInterface().get(category: category, name: key)
      log.debug("Data retrieved successfully")
      return value
    }
  }

  /// Replaces the value under `category` and `key` with `value`.
  ///
  /// - Throws: `DidCommError` when the update fails; what opening Navia throws.
  public func update(category: String, key: String, value: String) async throws {
    try await withPromptCancellation {
      log.debug("Updating data - category: \(category)")
      try await lazyInterface().update(category: category, name: key, value: value)
      log.debug("Data updated successfully")
    }
  }

  /// Removes the value under `category` and `key`.
  ///
  /// - Throws: `DidCommError` when the removal fails, an entry the store does not hold included;
  ///   what opening Navia throws.
  public func remove(category: String, key: String) async throws {
    try await withPromptCancellation {
      log.debug("Removing data - category: \(category)")
      try await lazyInterface().remove(category: category, name: key)
      log.debug("Data removed successfully")
    }
  }

  /// Stores every pair of `items` under `category`, in one call.
  ///
  /// - Throws: `DidCommError` when storing fails; what opening Navia throws.
  public func insertBatch(category: String, items: [(key: String, value: String)]) async throws {
    try await withPromptCancellation {
      log.debug("Batch inserting \(items.count) items into category: \(category)")
      try await lazyInterface().insertBatch(category: category, items: items)
      log.debug("Batch insert completed successfully")
    }
  }

  /// The values of `keys` under `category` that the store holds, in one call: Android's
  /// `Map<String, String>`, as pairs in the order of its `LinkedHashMap`. A key named twice keeps
  /// its first place and its last value, keys being the same when their code units are.
  ///
  /// - Throws: `DidCommError` when the read fails; what opening Navia throws.
  public func getBatch(category: String, keys: [String]) async throws -> [(
    key: String, value: String
  )] {
    try await withPromptCancellation {
      log.debug("Batch getting \(keys.count) items from category: \(category)")
      let pairs = try await lazyInterface().getBatch(category: category, keys: keys)
      let found = Self.associated(pairs)
      log.debug("Batch get completed, found \(found.count) items")
      return found
    }
  }

  /// Every entry of `category`, as the store holds it: the key and the raw value bytes. Read-only,
  /// for the backup archive. The values are secrets in some categories, so nothing about them is
  /// logged.
  ///
  /// - Throws: `DidCommError` when the store cannot be read; what opening Navia throws.
  public func exportEntries(category: String) async throws -> [NaviaRawEntry] {
    try await withPromptCancellation {
      log.debug("Exporting entries - category: \(category)")
      return try await lazyInterface().exportEntries(category: category)
    }
  }

  /// Writes `entries` into `category` as they are, bytes untouched. Not atomic, and it fails on a
  /// key that already exists, so it is for a fresh store only (a restore on a new install). Unlike
  /// `insertBatch(category:items:)` it does not encode the values again.
  ///
  /// - Throws: `DidCommError` when a write fails; what opening Navia throws.
  public func importEntries(category: String, entries: [NaviaRawEntry]) async throws {
    try await withPromptCancellation {
      log.debug("Importing \(entries.count) entries - category: \(category)")
      try await lazyInterface().importEntries(category: category, entries: entries)
    }
  }

  // MARK: Operations that never open Navia

  /// Packs a routed message like `packRouted(_:from:to:)`, on the Navia that is open right now. It
  /// never opens Navia: the `delivered` receipt, a feature announcement and the resume of
  /// unconfirmed invite accepts use it, and a pack after the app lock closed Navia would reopen the
  /// store behind the login screen.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `ForeignMediatorError` when the
  ///   recipient's mediator is not this build's; `DidCommError` when packing fails.
  public func packRoutedIfOpen(_ message: String, from root: String, to: String) async throws
    -> RoutedFrame
  {
    try await withPromptCancellation {
      log.debug("Packing routed message on an open Navia")
      let from = try await senderDid(forRoot: root)
      // Before the ratchet seals: a refused message leaves no session state behind
      try await refuseLinkAccountIfOpen(from)
      let navia = try await currentInterface()
      let packed = try await navia.packRouted(
        try await sealed(message, from: from, to: to), from: from, to: to)
      let routed = try ownMediatorOnly(packed, payTo: to, payFrom: from)
      log.debug("Routed message packed successfully, size: \(routed.frame.utf16.count)")
      return routed
    }
  }

  /// Packs a direct message like `packDirect(_:from:to:)`, on the Navia that is open right now. It
  /// never opens Navia: the socket's ACK, the liveness probe and the control frames use it, and a
  /// pack after the app lock closed Navia would reopen the store behind the login screen.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when packing fails.
  public func packDirectIfOpen(_ message: String, from: String, to: String) async throws -> String {
    try await withPromptCancellation {
      log.debug("Packing direct message on an open Navia")
      // Before the ratchet seals: a refused message leaves no session state behind
      try await refuseLinkAccountIfOpen(from)
      let packed = try await currentInterface().packDirect(
        Self.outgoingMessage(message, from: from, to: to), from: from, to: to)
      log.debug("Direct message packed successfully, size: \(packed.utf16.count)")
      return packed
    }
  }

  /// The token that rings `peerDid` from `ownDid`, on the Navia that is open right now; it never
  /// opens Navia. The caller sends it in `call-relay`, so it is a secret the two DIDs share.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when `ownDid` is unknown or
  ///   the peer's key is unusable.
  public func callTokenIfOpen(ownDid: String, peerDid: String) async throws -> Data {
    try await withPromptCancellation {
      try await currentInterface().callToken(ownDid: ownDid, peerDid: peerDid)
    }
  }

  /// The verifier of the token that rings `ownDid` from `peerDid`, on the Navia that is open right
  /// now; it never opens Navia. It is all the mediator learns of the token.
  ///
  /// - Throws: As `callTokenIfOpen(ownDid:peerDid:)`.
  public func callVerifierIfOpen(ownDid: String, peerDid: String) async throws -> Data {
    try await withPromptCancellation {
      try await currentInterface().callVerifier(ownDid: ownDid, peerDid: peerDid)
    }
  }

  /// Checks a signed device list against the key of `expectedRoot`, on the Navia that is open right
  /// now; it never opens Navia. Nothing is stored: whether the root is pinned, the version is
  /// higher and the devices are unused is the caller's check.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when the list is not one
  ///   of `expectedRoot` or does not verify.
  public func verifyDeviceListIfOpen(blob: Data, expectedRoot: String) async throws
    -> VerifiedDevices
  {
    try await withPromptCancellation {
      try await currentInterface().verifyDeviceList(blob: blob, expectedRoot: expectedRoot)
    }
  }

  /// The list of `rootDid` at `version` naming `devices`, signed with the root's key. Only the
  /// device that holds that key can: the main device. It never opens Navia.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when a DID or key of the
  ///   list is malformed, there are more than four devices or the root's key is not in storage.
  public func signDeviceListIfOpen(rootDid: String, version: UInt32, devices: [ListedDevice])
    async throws -> Data
  {
    try await withPromptCancellation {
      try await currentInterface().signDeviceList(
        rootDid: rootDid, version: version, devices: devices)
    }
  }

  /// The closing of `did` (navia's `docs/protocol.md`, 5.15), signed with its `#key-1`. It never
  /// opens Navia.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when `did` is malformed or
  ///   its key is not in storage.
  public func signDidClosingIfOpen(did: String) async throws -> Data {
    try await withPromptCancellation {
      try await currentInterface().signDidClosing(did: did)
    }
  }

  /// The DID that `blob` closes. It never opens Navia.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when `blob` is no closing
  ///   or its signature does not verify.
  public func verifyDidClosingIfOpen(blob: Data) async throws -> String {
    try await withPromptCancellation {
      try await currentInterface().verifyDidClosing(blob: blob)
    }
  }

  /// The `dl` tag of the signed list `blob`. Pure: it opens nothing.
  public nonisolated func deviceListTag(_ blob: Data) throws -> String {
    try NaviaBinding.deviceListTag(blob)
  }

  /// Unpacks a message on the Navia that is open right now. It never opens Navia: the socket's
  /// decode stage uses it, and an unpack after the app lock closed Navia would reopen the store
  /// behind the login screen.
  ///
  /// The message comes back only with its sender proven (an authcrypt layer whose key is the
  /// `from`'s) and with `created_time` and `expires_time` set and current. A frame that fails any of
  /// that throws: `DidCommError.SenderNotProven`, `.Expired` and `.NotYetValid` are verdicts on the
  /// frame, and the last two come from this device's clock.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when unpacking fails.
  public func unpackMessageIfOpen(_ packedMessage: String) async throws
    -> NyxDomain.UnpackedMessage
  {
    try await withPromptCancellation {
      log.debug("Unpacking message on an open Navia, size: \(packedMessage.utf16.count)")
      let unpacked = try await currentInterface().unpack(packedMessage)
      log.debug("Message unpacked successfully")
      return unpacked
    }
  }

  /// Reads a value like `get(category:key:)`, from the Navia that is open right now. It never
  /// opens Navia: the socket's decode stage's store probe uses it, and a read after the app lock
  /// closed Navia would reopen the store behind the login screen.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when the read fails.
  public func getIfOpen(category: String, key: String) async throws -> String {
    try await withPromptCancellation {
      log.debug("Getting data on an open Navia - category: \(category)")
      let value = try await currentInterface().get(category: category, name: key)
      log.debug("Data retrieved successfully")
      return value
    }
  }

  /// Stores data like `insert(category:key:value:)`, in the Navia that is open right now. It
  /// never opens Navia: the resume of unconfirmed invite accepts writes with it, and it runs in the
  /// background, where a write after the app lock closed Navia would reopen the store behind the
  /// login screen.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when storing fails.
  public func insertIfOpen(category: String, key: String, value: String) async throws {
    try await withPromptCancellation {
      log.debug("Inserting data on an open Navia - category: \(category)")
      try await currentInterface().insert(category: category, name: key, value: value)
      log.debug("Data inserted successfully")
    }
  }

  /// Updates data like `update(category:key:value:)`, in the Navia that is open right now. It
  /// never opens Navia, for the same callers and the same reason as `insertIfOpen`.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when the update fails.
  public func updateIfOpen(category: String, key: String, value: String) async throws {
    try await withPromptCancellation {
      log.debug("Updating data on an open Navia - category: \(category)")
      try await currentInterface().update(category: category, name: key, value: value)
      log.debug("Data updated successfully")
    }
  }

  /// Removes data like `remove(category:key:)`, from the Navia that is open right now. It never
  /// opens Navia, for the same callers and the same reason as `insertIfOpen`.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when the removal fails.
  public func removeIfOpen(category: String, key: String) async throws {
    try await withPromptCancellation {
      log.debug("Removing data on an open Navia - category: \(category)")
      try await currentInterface().remove(category: category, name: key)
      log.debug("Data removed successfully")
    }
  }

  /// Deletes the private keys of `did`, a DID of ours made by `generateDid` that nothing sends
  /// from or receives on any more, from the Navia that is open right now. It never opens Navia:
  /// its caller runs in the background, where opening the store after the app lock closed it
  /// would reopen it behind the login screen.
  ///
  /// navia 1.5.0 has no call that deletes a DID. `generateDid` stores the DID's two private keys
  /// as entries of the store's `secret` category named `<did>#key-1` and `<did>#key-2`, and the
  /// store's `remove` takes that category. A key that is already gone counts as deleted, so a
  /// deletion that a crash cut off between the two keys can run again. Once they are gone nothing
  /// can be packed from `did` or unpacked for it.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when the store fails for
  ///   any other reason.
  public func removeDidKeysIfOpen(_ did: String) async throws {
    try await withPromptCancellation {
      // The DID stays out of the log, as everywhere in this type
      log.debug("Removing the keys of a DID on an open Navia")
      for fragment in Self.generatedKeyFragments {
        do {
          try await currentInterface().remove(
            category: Self.secretCategory, name: "\(did)#\(fragment)")
        } catch let error as DidCommError {
          guard case .DatabaseError = error, error.saysNotFound else { throw error }
        }
      }
      // The ratchet's account, sessions and pinned keys of the DID go with its keys
      try await ratchet?.forget(did: did)
      log.debug("Keys removed")
    }
  }

  // MARK: The ratchet

  /// A bundle for a peer to start a ratchet session with `did` from: `RatchetPacking.mintBundle`.
  ///
  /// - Throws: `PreconditionFailure` when the manager has no ratchet layer.
  public func mintRatchetBundle(_ did: String) async throws -> PeerBundle {
    try await requiredRatchet().mintBundle(did: did)
  }

  /// New members of a group: `RatchetPacking.peersAdded`.
  public func ratchetPeersAdded(ourGroupDid: String, memberDids: [String]) async throws {
    try await ratchet?.peersAdded(ourGroupDid: ourGroupDid, memberDids: memberDids)
  }

  /// Members gone from a group: `RatchetPacking.peersRemoved`.
  public func ratchetPeersRemoved(ourGroupDid: String, memberDids: [String]) async throws {
    try await ratchet?.peersRemoved(ourGroupDid: ourGroupDid, memberDids: memberDids)
  }

  /// Starts the outbound ratchet session to `peerDid` from its `bundle`:
  /// `RatchetPacking.startOutbound`.
  public func startRatchetSession(ourDid: String, peerDid: String, bundle: PeerBundle)
    async throws
  {
    try await requiredRatchet().startOutbound(ourDid: ourDid, peerDid: peerDid, bundle: bundle)
  }

  /// Moves the ratchet pair of `ourDid` from `oldPeerDid` to `newPeerDid` and starts the outbound
  /// session to it from `bundle`, with `alongside` in the same transaction:
  /// `RatchetPacking.rebindPeer`.
  public func rebindRatchetPeer(
    ourDid: String, oldPeerDid: String, newPeerDid: String, bundle: PeerBundle,
    alongside: @Sendable () async throws -> Void
  ) async throws {
    try await requiredRatchet().rebindPeer(
      ourDid: ourDid, oldPeerDid: oldPeerDid, newPeerDid: newPeerDid, bundle: bundle,
      alongside: alongside)
  }

  /// Whether a message from `from` to `to` waits for an Olm session: the pair has none yet. False
  /// without the ratchet layer.
  public func awaitsRatchetSession(from: String, to: String) async throws -> Bool {
    try await ratchet?.awaits(from: from, to: to) ?? false
  }

  /// Packs the update-release probe: a trust-ping from `did` to itself, routed, **without** the
  /// ratchet, on the Navia that is open right now. The probe DID is never advertised and no peer
  /// ever receives the frame; the mediator only checks the sender's build against `min_client`
  /// before it looks at the recipient. Refuses anything but a trust-ping, which the frame is
  /// built from `did` to `did` alone, so no peer message can leave bare through it.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `ForeignMediatorError` when the
  ///   recipient's mediator is not this build's; `DidCommError` when packing fails;
  ///   `SelfProbeTypeError` when `message` is not a trust-ping.
  public func packSelfProbeIfOpen(_ message: String, did: String) async throws -> RoutedFrame {
    try await withPromptCancellation {
      let plain = Self.outgoingMessage(message, from: did, to: did)
      guard plain.msgType == RatchetWire.typeSelfProbe else { throw SelfProbeTypeError() }
      log.debug("Packing the self probe on an open Navia")
      // Before the ratchet seals: a refused message leaves no session state behind
      try await refuseLinkAccountIfOpen(did)
      let packed = try await currentInterface().packRouted(plain, from: did, to: did)
      return try ownMediatorOnly(packed)
    }
  }

  private func requiredRatchet() throws -> any RatchetPacking {
    guard let ratchet else { throw RatchetLayerMissingError() }
    return ratchet
  }

  /// The DID a routed pack is made from for our root `root`: the one this device uses under it.
  private func senderDid(forRoot root: String) async throws -> String {
    try await ratchet?.senderDid(forRoot: root) ?? root
  }

  /// What a routed pack hands to Navia: `outgoingMessage(_:from:to:)`'s message, sealed in the
  /// ratchet unless its type goes bare. The session blob is committed before this returns.
  func sealed(_ message: String, from: String, to: String) async throws
    -> OutgoingDIDCommMessage
  {
    let plain = Self.outgoingMessage(message, from: from, to: to)
    guard let ratchet else { return plain }
    let outer = try await ratchet.seal(
      RatchetOutbound(
        id: plain.id, type: plain.msgType, body: plain.body, sentAt: Self.sentAt(of: message)),
      from: from, to: to)
    return OutgoingDIDCommMessage(
      id: outer.id, msgType: outer.type, body: outer.body, from: from, to: [to])
  }

  // MARK: Support

  /// The Navia instance, opened first when Navia is closed.
  ///
  /// - Throws: What `initialize()` throws; `NaviaInterfaceMissingError` when a close ran between
  ///   the open and this read.
  func lazyInterface() async throws -> any NaviaInterface {
    if !initialized {
      try await initialize()
    }
    guard let naviaInterface else { throw NaviaInterfaceMissingError() }
    return naviaInterface
  }

  /// The Navia instance that is open right now, read once; never opens one: Android's
  /// `onOpenInterface`. The caller holds the instance for its call, so a close that runs meanwhile
  /// cannot pull it away.
  ///
  /// - Throws: `NaviaClosedError` when no Navia is open.
  func currentInterface() throws(NaviaClosedError) -> any NaviaInterface {
    guard let naviaInterface else { throw NaviaClosedError() }
    return naviaInterface
  }

  /// Runs `body`, an operation, as Android's `withContext(ioDispatcher)` runs one: a task
  /// cancelled before it starts gets `CancellationError` without calling Navia, and a task
  /// cancelled while it runs gets it once `body` returns.
  ///
  /// The instance open as the operation starts is held until the operation is back on the queue. A
  /// call that keeps its instance in no local lets go of it as Navia returns, still off the queue,
  /// so a close that ran meanwhile would end it there. An operation that starts on a closed Navia
  /// opens its instance itself and holds nothing yet: `closeLocked()` keeps it for such a one.
  func withPromptCancellation<T>(_ body: () async throws -> T) async throws -> T {
    try Task.checkCancellation()
    let held = naviaInterface
    if held == nil { openingOperations += 1 }
    defer {
      if held == nil {
        openingOperations -= 1
        if openingOperations == 0 { closedUnderOpening.removeAll() }
      }
      withExtendedLifetime(held) {}
    }
    let result = try await body()
    try Task.checkCancellation()
    return result
  }

  /// The frame of `packed` for the own socket, or a refusal when its service endpoint is not the
  /// own mediator's origin. Nothing leaves the manager for a frame this refuses.
  func ownMediatorOnly(_ packed: NaviaPackedFrame, payTo: String? = nil, payFrom: String? = nil)
    throws(ForeignMediatorError) -> RoutedFrame
  {
    guard MediatorOrigin.matches(packed.serviceEndpoint, origin: mediatorOrigin.origin) else {
      log.warning("Routed frame refused: the recipient names another mediator")
      throw ForeignMediatorError()
    }
    var routed = RoutedFrame(
      frame: packed.frame, ackId: packed.ackId,
      payRequired: payTo.map { [PayMark(did: $0, kind: .in)] } ?? [],
      payOptional: payFrom.map { [PayMark(did: $0, kind: .in)] } ?? [])
    routed.destination = payTo
    return routed
  }

  /// The time `message` was written, when its envelope names one (a resend or a replay); nil
  /// otherwise. Only a JSON integer is a time.
  static func sentAt(of message: String) -> Int64? {
    guard let json = try? JSONObject(parsing: message),
      case .integer(let millis) = json.opt(RatchetWire.fieldSentAt)
    else { return nil }
    return millis
  }

  /// The message every pack variant hands to Navia, as Android's `buildDidCommMessage` builds it
  /// with `org.json`: the `id`, `type` and `body` come from `message` when it is a JSON object
  /// (`optString`, so a number or an object comes as its text and a missing member falls back),
  /// and the recipient from `to` alone. Text that is not a JSON object becomes the body of a basic
  /// message with a fresh id.
  static func outgoingMessage(
    _ message: String, from: String, to: String, createdTime: UInt64? = nil
  ) -> OutgoingDIDCommMessage {
    let json: JSONObject
    if let parsed = try? JSONObject(parsing: message) {
      json = parsed
    } else {
      var basic = JSONObject()
      basic.put("id", WireLimits.newID())
      basic.put("type", DIDCommType.basicMessage.rawValue)
      basic.put("body", message)
      json = basic
    }
    return OutgoingDIDCommMessage(
      id: json.optString("id", fallback: WireLimits.newID()),
      msgType: json.optString("type", fallback: DIDCommType.basicMessage.rawValue),
      body: json.optString("body", fallback: message),
      from: from,
      to: [to],
      createdTime: createdTime)
  }

  /// `pairs` as Kotlin's `associate` puts them in a `LinkedHashMap`: a key that comes again keeps
  /// its first place and takes the later value. Keys compare by code units, as Kotlin's `String`
  /// keys do, where Swift's `String` equality takes canonically equivalent text for the same.
  static func associated(_ pairs: [(key: String, value: String)]) -> [(key: String, value: String)]
  {
    var result: [(key: String, value: String)] = []
    for pair in pairs {
      if let index = result.firstIndex(where: { $0.key.utf8.elementsEqual(pair.key.utf8) }) {
        result[index].value = pair.value
      } else {
        result.append(pair)
      }
    }
    return result
  }
}

/// The instance `NaviaManager`'s deinit hands its queue, holding the only reference to it, which
/// `drop()` lets go of on the queue.
private final class InstanceRelease: @unchecked Sendable {
  // Set before the block that drops it is queued, and cleared in that block: never by two threads
  // at once.
  private var interface: (any NaviaInterface)?

  init(_ interface: (any NaviaInterface)?) {
    self.interface = interface
  }

  /// Releases the instance, unless something else still holds it.
  func drop() {
    interface = nil
  }
}
