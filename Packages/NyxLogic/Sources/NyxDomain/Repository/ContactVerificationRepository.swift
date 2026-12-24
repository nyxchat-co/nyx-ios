import NyxProtocol

/// Contact verification and recognition over the chats of this device
/// (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet", "Contact verification"):
/// nyx-android's `ContactVerificationRepository`. A chat is verified by the two pairwise DIDs it
/// binds and never by the ratchet identity key, so a restore does not undo it; the method is stored
/// and never shown.
///
/// Recognition keeps a contact from becoming a second chat. The device that shows a code tags its
/// kept chats (`knownTags`); the one that reads the code looks for a tag of a chat of its own
/// (`recognise`), and sends nothing when it finds one. A chat takes part only with a pair secret,
/// which it gets with its activation (`activateScan`, `activateShownInvite`).
public protocol ContactVerificationRepository: Sendable {
  /// Applies a `contact-confirm` that arrived in the direct chat `conversationId` from `peerDid`,
  /// sent to `ourDid`: when `proof` answers one of the codes this device still shows and never
  /// exported (`ContactFingerprint.confirmProof`), that chat is verified. The contact read the code
  /// in person and said so.
  ///
  /// - Returns: whether a code matched and the chat was verified.
  func applyContactConfirm(conversationId: String, peerDid: String, ourDid: String, proof: [UInt8])
    async throws -> Bool

  /// Applies a `contact-merge` that arrived in the direct chat `conversationId` from `peerDid`,
  /// sent to `ourDid`: when the proof is the chat's own (`ContactFingerprint.mergeProof`) and this
  /// device has an active direct chat with exactly the two DIDs the frame names, that chat is
  /// folded into `conversationId`. A merge that arrives before the new chat is active (the code's
  /// owner finishes its accept after the scanner has answered it) is kept on the record of that
  /// accept and done by `foldInto` once the chat is. Nothing is folded into a blocked or hidden
  /// chat.
  ///
  /// - Returns: whether a chat was folded or the merge was kept.
  func applyContactMerge(
    conversationId: String, peerDid: String, ourDid: String, merge: ContactMergeBody
  ) async throws -> Bool

  /// The person said they read the code of `codeDid` and `nonce` in person: the direct chat
  /// `conversationId` is marked verified and a `contact-confirm` is queued in it, proving the
  /// nonce (`ContactFingerprint.confirmProof`). Repeating it queues the one frame once.
  ///
  /// - Returns: whether the chat is an active direct chat and the frame was queued.
  func confirmInPerson(conversationId: String, codeDid: String, nonce: String) async throws -> Bool

  /// Queues a `contact-merge` in the chat `keeping`, which tells its peer to fold the chat
  /// `folding` into it, and folds `folding` into `keeping` here: its messages move and its DIDs
  /// are let go. The frame is queued first, so a failure here never leaves the peer folded and this
  /// device not.
  ///
  /// - Returns: whether both are active direct chats, `keeping` holds a pair secret and the fold
  ///   was done.
  func mergeChats(keeping: String, folding: String) async throws -> Bool

  /// Folds `folding` into `keeping`, as `applyContactMerge` does for a frame whose chat was not
  /// active yet: the accept that held the frame calls it once the chat is. Both must be active
  /// direct chats and `keeping` neither blocked nor hidden.
  ///
  /// - Returns: the chat that stays, or nil when the fold was not done.
  func foldInto(folding: String, keeping: String) async throws -> String?

  /// Keeps on the scanner's PENDING row `conversationId` how it got its code (`intake`) and the
  /// code's `nonce`. Only a camera scan can verify the chat when the inviter says the code was
  /// `shown` only on its screen.
  ///
  /// - Returns: whether the row was still PENDING and was written. A false answer leaves the scan
  ///   unverifiable, which is the safe side.
  func recordScan(conversationId: String, intake: ScanIntake, nonce: String) async throws -> Bool

  /// The recognition tags of the kept chats of this device for the code of `codeDid` and `nonce`,
  /// the most recently active first: one for each active direct chat that is not hidden, not
  /// blocked and holds a pair secret. The caller seals them with random ones up to the set's size.
  func knownTags(codeDid: String, nonce: String) async throws -> [[UInt8]]

  /// The kept chat of this device, hidden ones excluded, that holds a pair secret and whose tag
  /// for the code of `codeDid` and `nonce` is in `known`; nil when none does. The chat
  /// `excluding` is never the answer. A blocked chat is an answer only with `includingBlocked`: the
  /// scanner still tells the person a code is a blocked contact's, but nothing is ever folded into
  /// one.
  func recognise(
    known: KnownTags, codeDid: String, nonce: String, excluding: String?, includingBlocked: Bool
  ) async throws -> KnownChat?

  /// Lets go of the scanner's fresh DID `did` once the scan it was made for is no longer a
  /// pairing: it is advertised again as it now stands and its keys are removed, best effort.
  func releaseScanDid(_ did: String) async

  /// The scanner's PENDING row `conversationId` goes ACTIVE, once, takes the chat's `pair` secret
  /// (nil when the accept carried none, or a malformed one) and what it kept of the scan is
  /// cleared. It is verified in the same write when the code was read with the camera and the
  /// inviter says it was `shown` only on its screen. Our DID in the chat is advertised again as the
  /// chat now stands, as every PENDING-to-ACTIVE change does.
  ///
  /// - Returns: whether the row was PENDING and is ACTIVE now.
  func activateScan(conversationId: String, shown: Bool, pair: [UInt8]?) async throws -> Bool

  /// The inviter's hidden PENDING row `conversationId` goes ACTIVE, once, and is verified in the
  /// same write: the code it answered was never exported, so only a device that saw its screen
  /// could have scanned it. The advertise follows as for `activateScan`.
  ///
  /// - Returns: whether the row was PENDING and is ACTIVE now.
  func activateShownInvite(conversationId: String) async throws -> Bool

  /// Marks the direct chat `conversationId` verified by `via`, when it is ACTIVE and not verified
  /// yet.
  ///
  /// - Returns: whether it was marked now.
  func markVerified(conversationId: String, via: VerifiedVia) async throws -> Bool

  /// Clears the verification of the direct chat `conversationId`, whatever method set it.
  ///
  /// - Returns: whether it was verified and is not any more.
  func clearVerification(conversationId: String) async throws -> Bool

  /// What the contact screen shows for the ACTIVE direct chat `conversationId`, or nil for any
  /// other chat.
  func securityOf(conversationId: String) async throws -> ContactSecurity?

  /// What `link` says about the ACTIVE direct chats of this device.
  func resolveLink(_ link: VerifyLink) async throws -> LinkMatch
}
