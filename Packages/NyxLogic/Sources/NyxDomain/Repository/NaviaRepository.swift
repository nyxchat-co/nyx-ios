import NyxFoundation
import NyxProtocol

/// The DIDComm operations of the Navia library: DID generation, packing messages
/// (<https://identity.foundation/didcomm-messaging/spec/>), and key-value storage in its encrypted
/// database. A received message is unpacked by the socket manager, which hands on only a message
/// whose sender Navia proved, and by no operation here.
public protocol NaviaRepository: Sendable {
  /// Generates a new DID for the current user, reachable at `serviceEndpoint`, with
  /// `routingKeys` for message forwarding.
  ///
  /// - Returns: the generated DID, or the error.
  func generateDID(serviceEndpoint: String, routingKeys: [String]) async -> AppResult<String>

  /// Generates a DID like `generateDID(serviceEndpoint:routingKeys:)` and records it as a whistle
  /// account before it is handed back. Only a DID made here is a whistle DID: the main socket
  /// refuses to pack from it, and its frames go on its own link only.
  ///
  /// - Returns: the generated DID, or the error; a DID whose record could not be written is never
  ///   returned.
  func generateWhistleDID(serviceEndpoint: String, routingKeys: [String]) async
    -> AppResult<String>

  /// Packs `message` for the peer `recipientDID` as a sealed-sender frame for the peer's mediator.
  ///
  /// The message is authcrypted from `senderDID` to the recipient, that frame is anoncrypted to the
  /// recipient again, and the result travels as the attachment of a forward anoncrypted to the
  /// mediator the recipient's DID document names. The mediator finds no sender in it, and nothing
  /// is signed.
  ///
  /// - Parameter recipientDID: The recipient's DID, not the mediator's.
  /// - Returns: the frame and the id its ACK or NACK names, or the error. A recipient whose mediator
  ///   is not this build's mediator is an error.
  func packRouted(_ message: String, senderDID: String, recipientDID: String) async
    -> AppResult<RoutedFrame>

  /// Stores `value` under `category` and `key` in the encrypted database.
  func storeSecureData(category: String, key: String, value: String) async -> AppResult<Void>

  /// The value under `category` and `key` in the encrypted database; nil when there is none.
  func getSecureData(category: String, key: String) async -> AppResult<String?>

  /// Replaces the value under `category` and `key` in the encrypted database with `value`.
  func updateSecureData(category: String, key: String, value: String) async -> AppResult<Void>

  /// Removes the value under `category` and `key` from the encrypted database.
  func removeSecureData(category: String, key: String) async -> AppResult<Void>

  /// Opens the Navia database and prepares the DIDComm interface.
  ///
  /// Idempotent: calls after a successful initialization return immediately. Every other
  /// operation initializes lazily on first use, so call this as an eager warm-up once the user is
  /// authenticated.
  ///
  /// - Throws: the DIDComm or native-library failure when initialization fails. Callers catch it
  ///   and map it to their own error state.
  func initialize() async throws

  /// Whether Navia is initialized and ready.
  func isInitialized() async -> Bool

  /// Closes Navia and releases its native resources.
  func close() async

  /// Members joined the group whose DID of ours is `ourGroupDid`: for each whose group DID is
  /// greater than ours, asks it for an Olm session (the smaller group DID of a pair makes the first
  /// move, so the two never both start one), then applies the `init`s that arrived from members
  /// the roster had not listed yet. Best effort: it never fails.
  func ratchetPeersAdded(ourGroupDid: String, memberDids: [String]) async

  /// The members `memberDids` of `ourGroupDid`'s group are gone: their sessions and pinned keys go.
  /// Never fails.
  func ratchetPeersRemoved(ourGroupDid: String, memberDids: [String]) async

  /// Mints a one-time key for the pairwise Olm ratchet and returns it with the identity key as the
  /// bundle a peer starts a session from: the `rk` of an invite QR, a group invite or a whistle
  /// accept. The account of `did` is created if it has none.
  func mintRatchetBundle(did: String) async -> AppResult<PeerBundle>

  /// Starts the outbound Olm session from `ourDid` to `peerDid` out of the peer's `bundle`, and
  /// pins its identity key: the next message to the peer is the pre-key message. Taking the same
  /// bundle again keeps the session it made.
  func startRatchetSession(ourDid: String, peerDid: String, bundle: PeerBundle) async
    -> AppResult<Void>

  /// Moves the ratchet pair of `ourDid` from `oldPeerDid` to `newPeerDid` in one transaction: the
  /// old peer's sessions and record go, and an outbound session to the new peer starts from its
  /// `bundle`, with the first frame and a resend owed to it. `alongside` runs in the same
  /// transaction, after the pair moved: the caller's own writes for the move. A failure of any of
  /// it, `alongside` throwing included, is an error result and leaves the old pair as it was. The
  /// new session is announced only once it is all committed, and taking the same bundle again
  /// keeps the session it made.
  func rebindRatchetPeer(
    ourDid: String, oldPeerDid: String, newPeerDid: String, bundle: PeerBundle,
    alongside: @Sendable () async throws -> Void
  ) async -> AppResult<Void>
}

extension NaviaRepository {
  /// `generateDID(serviceEndpoint:routingKeys:)` with no routing keys.
  public func generateDID(serviceEndpoint: String) async -> AppResult<String> {
    await generateDID(serviceEndpoint: serviceEndpoint, routingKeys: [])
  }
}
