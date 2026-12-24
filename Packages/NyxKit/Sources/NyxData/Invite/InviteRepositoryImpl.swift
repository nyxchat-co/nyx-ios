import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxSecurity
import os

/// The connection invitations of this device: the port of nyx-android's
/// `data/repository/InviteRepositoryImpl.kt`. It mints the QR codes this device offers, keeps the
/// pending-connection records they are answered against, sends the scanner's AUTH and INVITE, and
/// makes, records and finishes the inviter's accepts.
///
/// Our invite DIDs and the scanner's PENDING DIRECT DID are advertised as class `connection`, and
/// an offer the sweep removes, or one deleted, has its DID advertised again as it now stands.
///
/// The pending-connection records and their index live in Navia's store under
/// `pending_connections`, in the JSON Android writes, so a record reads the same on either
/// platform. No log line carries a DID, a nonce, an id, a name or an error's text: a failure is
/// named by its kind.
public final class InviteRepositoryImpl: InviteRepository {
  /// The Navia category of the pending-connection records and their index.
  static let pendingConnectionsCategory = "pending_connections"

  /// Key of the index record inside `pendingConnectionsCategory`. Cannot collide with a nonce,
  /// which is always 32 hex characters.
  static let pendingIndexKey = "__pending_index"

  // Field names of the stored pending-connection record and of the index
  static let fieldMyPairwiseDid = "my_pairwise_did"
  static let fieldMyServerDid = "my_server_did"
  static let fieldNonce = "nonce"
  static let fieldContactName = "contact_name"
  static let fieldTimestamp = "timestamp"
  static let fieldEntries = "entries"
  static let fieldAcceptedSenderDid = "accepted_sender_did"
  static let fieldAcceptedSenderName = "accepted_sender_name"
  static let fieldAcceptedAt = "accepted_at"
  static let fieldExported = "exported"
  static let fieldKind = "kind"
  static let fieldExpiresAt = "expires_at"
  static let fieldSlotId = "slot_id"
  static let fieldRequestedBy = "requested_by"
  static let fieldRequestNote = "request_note"
  static let fieldDeclined = "declined"
  static let fieldPairSecret = "pair"
  static let fieldMergeInto = "merge_into"

  /// The two ways an accept reaches Navia. `onDemand` goes through `NaviaRepository`, whose
  /// operations open Navia when it is closed, for the accept prompt and the other callers that run
  /// while the user is signed in; `openOnly` goes through `NaviaManager`'s `IfOpen` operations,
  /// which never open it, for `resumeUnconfirmedAccepts`. Each answers the way `NaviaRepository`
  /// does, a missing record included (a read of it succeeds with nil).
  enum NaviaMode {
    case onDemand
    case openOnly

    /// Whether these calls open Navia when it is closed.
    var opensNavia: Bool { self == .onDemand }
  }

  let webSocketRepository: any WebSocketRepository
  let naviaRepository: any NaviaRepository
  private let navia: any InviteNavia
  let mediatorAuthAdvertiser: any MediatorAdvertising
  private let accountStore: AccountStore
  let messageRepository: any MessageRepository
  let userRepository: any UserRepository
  let contactRepository: any ContactRepository
  let contactVerification: any ContactVerificationRepository
  let keyDirectory: any InviteKeyDirectory
  let slotDirectory: any InviteSlotDirectory
  let slotCodec: InviteSlotCodec
  let wordCode: WordCode
  let mailboxes: MailboxFlows?
  /// Closes the mailbox of an invite that expired; nil where there are no mailboxes.
  let mailboxCloser: (any MailboxClosing)?
  let pendingInvitationStore: PendingInvitationStore
  let mediatorDID: String
  let mediatorOrigin: MediatorOriginConfig
  let clock: any NyxClock
  let newID: @Sendable () -> String
  let randomBytes: @Sendable (Int) throws -> [UInt8]
  let log: NyxLog
  let flowLog: NyxLog
  /// Told the conversation of an accept that has just gone active, once: not for a repeat of an
  /// accept that was committed before.
  let onFirstCommit: @Sendable (String) -> Void
  let newContactRings: (any NewContactRings)?
  /// Pays for the mark a first contact needs; nil where nothing is paid.
  let payFunding: (any PayFunding)?
  /// Brings the main socket up for an accept that waited until nothing else kept it.
  let bringUpMainSocket: @Sendable () async -> Void

  /// Serializes `acceptInvitation`; the app holds one repository, so one lock covers the app.
  let acceptLock = AsyncLock()

  /// Held around every read-modify-write of the pending index (`pendingIndexKey`): the index is
  /// one record, rewritten whole. Without it, an accept burning one nonce on the reconnect path
  /// and `generateInviteLink` adding another could each write back the list they read, and the
  /// later write would drop the other's change: a new offer lost from the index is never
  /// re-advertised nor swept, and an accept recorded on it is never resumed. Taken after
  /// `acceptLock` where both are held.
  let indexLock = AsyncLock()

  /// How many accepts are waiting for `acceptLock`, or about to take it.
  let acceptLockWaiters = OSAllocatedUnfairLock(initialState: 0)

  /// How many index changes are waiting for `indexLock`, or about to take it.
  let indexLockWaiters = OSAllocatedUnfairLock(initialState: 0)

  /// The streams of `unconfirmedAccepts` being read, by the order they were made.
  private let cueReaders = OSAllocatedUnfairLock<
    (next: Int, all: [Int: AsyncStream<Void>.Continuation])
  >(initialState: (0, [:]))

  /// The repository over `naviaRepository` and `naviaManager`, the advertise writer, the user's
  /// preferences (the server DID), the message, user and contact repositories, minting pairwise
  /// DIDs routed through `mediatorDID` (`MediatorEndpoint.mediatorDID`) with `mediatorOrigin` as
  /// their service endpoint.
  public convenience init(
    webSocketRepository: any WebSocketRepository,
    naviaRepository: any NaviaRepository,
    naviaManager: NaviaManager,
    mediatorAuthAdvertiser: any MediatorAdvertising,
    accountStore: AccountStore,
    messageRepository: any MessageRepository,
    userRepository: any UserRepository,
    contactRepository: any ContactRepository,
    contactVerification: any ContactVerificationRepository,
    keyDirectory: any InviteKeyDirectory,
    slotDirectory: any InviteSlotDirectory,
    slotCodec: InviteSlotCodec,
    wordCode: WordCode,
    pendingInvitationStore: PendingInvitationStore,
    mediatorDID: String,
    mediatorOrigin: MediatorOriginConfig,
    mailboxes: MailboxFlows? = nil,
    mailboxCloser: (any MailboxClosing)? = nil,
    onFirstCommit: @escaping @Sendable (String) -> Void = { _ in },
    newContactRings: (any NewContactRings)? = nil,
    payFunding: (any PayFunding)? = nil,
    bringUpMainSocket: @escaping @Sendable () async -> Void = {}
  ) {
    self.init(
      webSocketRepository: webSocketRepository, naviaRepository: naviaRepository,
      navia: naviaManager, mediatorAuthAdvertiser: mediatorAuthAdvertiser,
      accountStore: accountStore, messageRepository: messageRepository,
      userRepository: userRepository, contactRepository: contactRepository,
      contactVerification: contactVerification,
      keyDirectory: keyDirectory, slotDirectory: slotDirectory, slotCodec: slotCodec,
      wordCode: wordCode, pendingInvitationStore: pendingInvitationStore,
      mediatorDID: mediatorDID, mediatorOrigin: mediatorOrigin, clock: SystemClock(),
      newID: WireLimits.newID, randomBytes: { try SecureRandom.bytes(count: $0) },
      log: NyxLog(.contacts), flowLog: NyxLog(.contacts), mailboxes: mailboxes,
      mailboxCloser: mailboxCloser, onFirstCommit: onFirstCommit,
      newContactRings: newContactRings, payFunding: payFunding,
      bringUpMainSocket: bringUpMainSocket)
  }

  init(
    webSocketRepository: any WebSocketRepository,
    naviaRepository: any NaviaRepository,
    navia: any InviteNavia,
    mediatorAuthAdvertiser: any MediatorAdvertising,
    accountStore: AccountStore,
    messageRepository: any MessageRepository,
    userRepository: any UserRepository,
    contactRepository: any ContactRepository,
    contactVerification: any ContactVerificationRepository,
    keyDirectory: any InviteKeyDirectory,
    slotDirectory: any InviteSlotDirectory,
    slotCodec: InviteSlotCodec,
    wordCode: WordCode,
    pendingInvitationStore: PendingInvitationStore,
    mediatorDID: String,
    mediatorOrigin: MediatorOriginConfig,
    clock: any NyxClock,
    newID: @escaping @Sendable () -> String,
    randomBytes: @escaping @Sendable (Int) throws -> [UInt8],
    log: NyxLog,
    flowLog: NyxLog,
    mailboxes: MailboxFlows? = nil,
    mailboxCloser: (any MailboxClosing)? = nil,
    onFirstCommit: @escaping @Sendable (String) -> Void = { _ in },
    newContactRings: (any NewContactRings)? = nil,
    payFunding: (any PayFunding)? = nil,
    bringUpMainSocket: @escaping @Sendable () async -> Void = {}
  ) {
    self.mailboxes = mailboxes
    self.mailboxCloser = mailboxCloser
    self.webSocketRepository = webSocketRepository
    self.naviaRepository = naviaRepository
    self.navia = navia
    self.mediatorAuthAdvertiser = mediatorAuthAdvertiser
    self.accountStore = accountStore
    self.messageRepository = messageRepository
    self.userRepository = userRepository
    self.contactRepository = contactRepository
    self.contactVerification = contactVerification
    self.keyDirectory = keyDirectory
    self.slotDirectory = slotDirectory
    self.slotCodec = slotCodec
    self.wordCode = wordCode
    self.pendingInvitationStore = pendingInvitationStore
    self.mediatorDID = mediatorDID
    self.mediatorOrigin = mediatorOrigin
    self.clock = clock
    self.newID = newID
    self.randomBytes = randomBytes
    self.log = log
    self.flowLog = flowLog
    self.onFirstCommit = onFirstCommit
    self.newContactRings = newContactRings
    self.payFunding = payFunding
    self.bringUpMainSocket = bringUpMainSocket
  }

  /// Hot, with no replay, as Android's `MutableSharedFlow(extraBufferCapacity = 1,
  /// onBufferOverflow = DROP_OLDEST)`: each access registers a stream that sees the cues sent from
  /// then on, those it has not taken yet merged into one.
  public var unconfirmedAccepts: AsyncStream<Void> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let id = cueReaders.withLock { readers in
      defer { readers.next += 1 }
      readers.all[readers.next] = continuation
      return readers.next
    }
    continuation.onTermination = { [weak self] _ in
      _ = self?.cueReaders.withLock { $0.all.removeValue(forKey: id) }
    }
    return stream
  }

  /// How many streams of `unconfirmedAccepts` are registered and not ended, for the tests.
  var unconfirmedAcceptReaderCount: Int { cueReaders.withLock { $0.all.count } }

  /// How many accepts are waiting for the accept lock, or about to take it, for the tests.
  var acceptLockWaiterCount: Int { acceptLockWaiters.withLock { $0 } }

  /// How many index changes are waiting for the index lock, or about to take it, for the tests.
  var indexLockWaiterCount: Int { indexLockWaiters.withLock { $0 } }

  /// One accept that ended unfinished, for every stream of `unconfirmedAccepts` being read.
  func cueUnconfirmedAccept() {
    let readers = cueReaders.withLock { Array($0.all.values) }
    for reader in readers { reader.yield() }
  }

  // MARK: - Invitations

  /// Mints a pairwise DID routed through the mediator, advertises it as class `connection` and
  /// stores the pending connection an INVITE is validated against, then answers the QR code's
  /// JSON: `{"did", "nonce", "name", "rk"}` with `rk` the keys `InviteKeys` writes, the name cut to
  /// `AppConstants.Invite.maxQRNameLength` UTF-16 units. Sweeps the expired offers first, once the socket is connected.
  ///
  /// A cancelled caller gets an error whose cause is the `CancellationError`, where Android's
  /// throws `CancellationException`.
  public func generateInviteLink(contactName: String) async -> AppResult<String> {
    do {
      log.debug("Generating invite link")

      // Without prekey/1 no code can carry a kem fingerprint: refused before any DID is made
      guard keyDirectory.listed() else {
        return .error(Self.keyUnavailable(permanent: true))
      }

      let prepared: PreparedInvite
      switch try await prepareInvite() {
      case .success(let made): prepared = made
      case .failure(let error): return .error(error)
      }
      let myServerDid = prepared.serverDid
      let myPairwiseDid = prepared.did
      let bundle = prepared.bundle
      let nonce = try generateSecureNonce()

      if case .failed(let permanent) = try await keyDirectory.publish(
        did: myPairwiseDid, kem: bundle.kem)
      {
        mediatorAuthAdvertiser.advertiseLater(myPairwiseDid)
        return .error(Self.keyUnavailable(permanent: permanent))
      }

      // A QR code that was shown and never exported can be read by nobody now: its recognition
      // slot goes before the new one is put, so the screens opened over a day never fill the
      // mediator's cap of open slots.
      for shown in await shownCodes() { await dropKnownTags(did: shown.did, nonce: shown.nonce) }
      await publishKnownTags(did: myPairwiseDid, nonce: nonce)

      // The record an incoming INVITE is validated against, so it is written before the QR code
      // is handed to the user.
      var pendingData = JSONObject()
      pendingData.put(Self.fieldMyPairwiseDid, myPairwiseDid)
      pendingData.put(Self.fieldMyServerDid, myServerDid)
      pendingData.put(Self.fieldNonce, nonce)
      pendingData.put(Self.fieldContactName, contactName)
      pendingData.put(Self.fieldTimestamp, clock.currentTimeMillis)
      pendingData.put(
        Self.fieldPairSecret, Base64Url.encode(try randomBytes(ContactFingerprint.pairSecretBytes)))

      // Stored, then indexed, as on Android. A record that ends unindexed (the caller cancelled
      // during the store or the index write) is one no sweep would ever find, for a QR code
      // never handed out, so it is taken back out.
      let storeResult: AppResult<Void>
      do {
        storeResult = try await naviaRepository.storeSecureData(
          category: Self.pendingConnectionsCategory, key: nonce,
          value: Self.text(of: pendingData)
        ).rethrowingCancellation()
        if case .success = storeResult {
          try await indexPendingConnection(nonce, createdAt: clock.currentTimeMillis)
        }
      } catch {
        await discardUnindexedPendingConnection(nonce, pairwiseDid: myPairwiseDid)
        throw error
      }
      switch storeResult {
      case .success:
        // The QR code carries the pairwise DID, not the server DID. The name is cut to the bound
        // validateConnectionCode enforces, so this device can never mint a QR code its own
        // scanner would reject.
        var qrData = JSONObject()
        qrData.put("did", myPairwiseDid)
        qrData.put("nonce", nonce)
        qrData.put(
          "name",
          AndroidText.prefix(contactName, utf16Units: AppConstants.Invite.maxQRNameLength))
        // The identity key, one-time key, capability byte and kem fingerprint the scanner starts
        // the Olm session from
        qrData.put("rk", bundle.inviteKeys().encoded())
        log.debug("Generated QR code data")
        markInvites()
        return .success(Self.text(of: qrData))
      case .error(let error):
        log.error("Failed to store pending connection (\(errorTypeName(error)))")
        return .error(.generalError(message: "Failed to store pending connection"))
      case .loading:
        return .error(.generalError(message: "Unexpected loading state"))
      }
    } catch {
      if !(error is CancellationError) {
        log.error("Failed to generate invite link (\(errorTypeName(error)))")
      }
      return .error(error.toAppError())
    }
  }

  /// Puts the open slot beside the code's key: the sealed set of the recognition tags of this
  /// device's kept chats, which a scanner reads to learn whether the code is a contact's. Best
  /// effort: with no set, the code is answered as a stranger's would be.
  private func publishKnownTags(did: String, nonce: String) async {
    do {
      let real = try await contactVerification.knownTags(codeDid: did, nonce: nonce)
      let locator = KnownTagsBlob.locate(codeDid: did, nonce: nonce)
      let blob = try KnownTagsBlob.seal(KnownTags.build(real), under: locator)
      let put = try await slotDirectory.put(
        did: did, id: locator.id, blob: blob, open: true,
        ttl: AppConstants.Invite.pendingConnectionTTL)
      if case .ok = put { return }
      flowLog.warning("The recognition set was not stored")
    } catch {
      if !(error is CancellationError) {
        flowLog.warning("The recognition set could not be made (\(errorTypeName(error)))")
      }
    }
  }

  /// Drops the open recognition slot of the QR code `nonce`; one that could not be reached is kept
  /// in the list of slots to drop, and lapses with the code otherwise.
  func dropKnownTags(did: String, nonce: String) async {
    await dropOrKeep(did: did, id: KnownTagsBlob.locate(codeDid: did, nonce: nonce).id)
  }

  /// A fresh invite DID: advertised, with the one-time keys of its first session.
  struct PreparedInvite: Sendable {
    let did: String
    let serverDid: String
    let bundle: PeerBundle
  }

  /// The DID an invite (a QR code or a word code) is made on, its advertise and its keys. Nothing
  /// is stored or published yet; a failure after the DID exists closes it again.
  func prepareInvite() async throws -> Result<PreparedInvite, AppError> {
    guard let myServerDid = try await getOrGenerateServerDid() else {
      return .failure(.generalError(message: "Failed to get server DID"))
    }

    guard mailboxes?.anonymity.isOn == true || webSocketRepository.isConnected else {
      log.error("WebSocket NOT CONNECTED! Cannot generate invite")
      return .failure(
        .generalError(message: "WebSocket not connected. Please check your connection."))
    }
    log.debug("WebSocket connected, proceeding with invite generation")

    // Expired pending connections are dead weight that still hold a pairwise DID.
    // Swept only once connected: a sweep removes the record, so a closing advertise it could
    // not send would be lost with it (docs/protocols/push.md, "Advertise attributes and hints").
    try await sweepExpiredInvites()

    // The pairwise DID for this contact. The server DID is the socket DID:
    // the connection AUTH on every dial identifies it, and the mediator writes its ACKs
    // straight onto this socket rather than routing them through DIDS_MAP, so it is never
    // advertised; only the DIDs peers send to (like this one) go into the mediator's DIDS_MAP.
    // Its routing key is the mediator's fixed DID only. The service endpoint is the mediator's
    // own origin (https://host), the one it minted its DID with, taken from the build's
    // mediator URL.
    guard let serviceEndpoint = mediatorOrigin.origin else {
      return .failure(.generalError(message: "Mediator origin is not configured"))
    }
    let didResult =
      if let mailboxes {
        await mailboxes.receiveDids.mint(
          serviceEndpoint: serviceEndpoint, routingKeys: [mediatorDID])
      } else {
        try await naviaRepository.generateDID(
          serviceEndpoint: serviceEndpoint, routingKeys: [mediatorDID]
        ).rethrowingCancellation()
      }
    try Task.checkCancellation()
    let myPairwiseDid: String
    switch didResult {
    case .success(let did):
      myPairwiseDid = did
    case .error(let error):
      log.error("Failed to generate DID (\(errorTypeName(error)))")
      return .failure(.generalError(message: "Failed to generate DID for peer"))
    case .loading:
      return .failure(.generalError(message: "Unexpected loading state during DID generation"))
    }
    log.debug("Generated pairwise DID")

    // Advertised (AUTH #2) so the mediator routes to the pairwise DID. An invite still pending
    // is class `connection` (docs/protocols/push.md, "Advertise attributes and hints").
    switch try await mediatorAuthAdvertiser.advertise(
      myPairwiseDid, request: .opening(.connection))
    {
    case .success:
      log.debug("AUTH #2 (pairwise) sent successfully, ACK received")
    case .error(let error):
      log.error("Failed to send AUTH message (\(errorTypeName(error)))")
      return .failure(.generalError(message: "Failed to authenticate to server"))
    case .loading:
      return .failure(.generalError(message: "Timeout waiting for server ACK"))
    }

    // The one-time keys and the ML-KEM key, which is too long for a code: the mediator keeps it
    // for the scanner and the code carries its fingerprint. Both come before the pending
    // record, so a refusal leaves no record, and no code is shown for a key the mediator did not
    // store. The DID was advertised above, so a refusal closes it again.
    guard case .success(let bundle) = await naviaRepository.mintRatchetBundle(did: myPairwiseDid)
    else {
      mediatorAuthAdvertiser.advertiseLater(myPairwiseDid)
      return .failure(.generalError(message: "Failed to mint a ratchet bundle"))
    }
    return .success(PreparedInvite(did: myPairwiseDid, serverDid: myServerDid, bundle: bundle))
  }

  /// The failure of a code whose ML-KEM key the mediator would not store; the cause tells the
  /// retry whether asking again can help.
  private static func keyUnavailable(permanent: Bool) -> AppError {
    .generalError(
      message: "The invite key could not be stored",
      cause: InviteKeyUnavailableError(permanent: permanent))
  }

  // MARK: - Server DID and nonce

  /// The server DID (for receiving messages), created by Navia and stored on first use: the
  /// DID the WebSocket connection authenticates with. Nil when it can be neither read nor
  /// generated. A stored DID the database will not read is not replaced: that would register a
  /// second DID with the mediator.
  func getOrGenerateServerDid() async throws -> String? {
    let stored: String?
    do {
      stored = try await accountStore.get()?.mediatorDid
    } catch {
      log.error("Failed to read server DID (\(errorTypeName(error)))")
      return nil
    }
    if let stored { return stored }

    // A new server DID, without routing keys
    let didResult = try await naviaRepository.generateDID(
      serviceEndpoint: MediatorPlaintext.typeAuth, routingKeys: []
    ).rethrowingCancellation()
    switch didResult {
    case .success(let serverDid):
      do {
        try await accountStore.setMediatorDid(serverDid)
        log.debug("Generated new server DID")
      } catch {
        log.error("Failed to save server DID (\(errorTypeName(error)))")
      }
      return serverDid
    case .error(let error):
      log.error("Failed to generate server DID (\(errorTypeName(error)))")
      return nil
    case .loading:
      return nil
    }
  }

  /// A nonce from the system's secure generator: 16 bytes (128 bits) as lower-case hex.
  func generateSecureNonce() throws -> String {
    try randomBytes(16).map { byte in
      let hex = String(byte, radix: 16)
      return byte < 0x10 ? "0" + hex : hex
    }.joined()
  }

  // MARK: - Navia

  func read(_ key: String, _ mode: NaviaMode) async throws -> AppResult<String?> {
    switch mode {
    case .onDemand:
      return try await naviaRepository.getSecureData(
        category: Self.pendingConnectionsCategory, key: key
      ).rethrowingCancellation()
    case .openOnly:
      let navia = navia
      return try await Self.onOpenNavia("Failed to retrieve data") { () async throws -> String? in
        do {
          return try await navia.getIfOpen(category: Self.pendingConnectionsCategory, key: key)
        } catch let error where NaviaManager.isMissingEntry(error) {
          // A missing record reads as nil, as NaviaRepositoryImpl.getSecureData has it
          return nil
        }
      }
    }
  }

  func insert(_ key: String, value: String, _ mode: NaviaMode) async throws
    -> AppResult<Void>
  {
    switch mode {
    case .onDemand:
      return try await naviaRepository.storeSecureData(
        category: Self.pendingConnectionsCategory, key: key, value: value
      ).rethrowingCancellation()
    case .openOnly:
      let navia = navia
      return try await Self.onOpenNavia("Failed to store data") {
        try await navia.insertIfOpen(
          category: Self.pendingConnectionsCategory, key: key, value: value)
      }
    }
  }

  func update(_ key: String, value: String, _ mode: NaviaMode) async throws
    -> AppResult<Void>
  {
    switch mode {
    case .onDemand:
      return try await naviaRepository.updateSecureData(
        category: Self.pendingConnectionsCategory, key: key, value: value
      ).rethrowingCancellation()
    case .openOnly:
      let navia = navia
      return try await Self.onOpenNavia("Failed to update data") {
        try await navia.updateIfOpen(
          category: Self.pendingConnectionsCategory, key: key, value: value)
      }
    }
  }

  func remove(_ key: String, _ mode: NaviaMode) async throws -> AppResult<Void> {
    switch mode {
    case .onDemand:
      return try await naviaRepository.removeSecureData(
        category: Self.pendingConnectionsCategory, key: key
      ).rethrowingCancellation()
    case .openOnly:
      let navia = navia
      return try await Self.onOpenNavia("Failed to remove data") {
        try await navia.removeIfOpen(category: Self.pendingConnectionsCategory, key: key)
      }
    }
  }

  func pack(_ message: String, from: String, to: String, _ mode: NaviaMode) async throws
    -> AppResult<RoutedFrame>
  {
    switch mode {
    case .onDemand:
      return try await naviaRepository.packRouted(message, senderDID: from, recipientDID: to)
        .rethrowingCancellation()
    case .openOnly:
      let navia = navia
      return try await Self.onOpenNavia("Failed to pack message") {
        try await navia.packRoutedIfOpen(message, from: from, to: to)
      }
    }
  }

  /// `call`'s value as a success and any failure as an error, as `NaviaRepository` answers
  /// (`"<what>: <type>"`, by the failure's type only: Navia's text can quote DIDs, and callers
  /// log this error), except a closed Navia (`NaviaClosedError`) and a cancellation, which reach
  /// the caller as thrown.
  private static func onOpenNavia<T>(
    _ what: String, _ call: () async throws -> T
  ) async throws -> AppResult<T> {
    do {
      return .success(try await call())
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch let closed as NaviaClosedError {
      throw closed
    } catch {
      return .error(
        .generalError(
          message: "\(what): \(errorTypeName(error))"))
    }
  }
}
