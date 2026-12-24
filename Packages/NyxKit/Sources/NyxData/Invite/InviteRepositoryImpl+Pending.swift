import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxSecurity
import os

/// The connections and invitations waiting for an answer, and their indexes.
extension InviteRepositoryImpl {
  public func findPendingConnection(nonce: String) async throws -> PendingConnection? {
    switch try await readPendingConnection(nonce, .onDemand) {
    case .success(let pending): return pending
    case .failure(let error): throw error
    }
  }

  /// The pending connection stored under `nonce`: nil when there is none or it is unusable, and a
  /// failure when the store could not be read. A failed read says nothing about the record, which
  /// may still hold a live accept.
  func readPendingConnection(_ nonce: String, _ mode: NaviaMode) async throws -> Result<
    PendingConnection?, AppError
  > {
    if AndroidText.isBlank(nonce) || KotlinText.equals(nonce, Self.pendingIndexKey) {
      return .success(nil)
    }

    switch try await read(nonce, mode) {
    case .success(let raw):
      guard let raw, !AndroidText.isBlank(raw) else { return .success(nil) }
      return .success(parsePendingConnection(raw, nonce: nonce))
    case .error(let error):
      log.warning("Could not read pending connection (\(errorTypeName(error)))")
      return .failure(error)
    case .loading:
      return .failure(.generalError(message: "Unexpected loading state"))
    }
  }

  /// Filters the index by its own timestamp before reading any record
  /// (`possiblyLiveIndexEntries`). Expired entries leave the index only through
  /// `sweepExpiredInvites`, run by an invite and by a connection that lists `push/1`, so against
  /// any other mediator they can pile up between invites, and each record read is a secure-store
  /// round trip on every reconnect. The record-level `PendingConnection.isLive(now:)` check stays
  /// as well: the record's timestamps are the ones an INVITE and an accept are judged by.
  ///
  /// No sweep here: this is a read, and the sweep's caller decides when deletes may run.
  public func pendingInviteDids() async throws -> [String] {
    let now = clock.currentTimeMillis
    var dids: [String] = []
    for entry in try await possiblyLiveIndexEntries(now: now, .onDemand) {
      guard case .success(let record) = try await readPendingConnection(entry.nonce, .onDemand),
        let pending = record, pending.isLive(now: now)
      else { continue }
      dids.append(pending.myPairwiseDid)
    }
    return distinctTexts(dids)
  }

  public func waitingInviteDids() async throws -> [String] {
    let now = clock.currentTimeMillis
    let requested = Set(try await pendingInvitationStore.getAll().map(\.inviteId))
    var dids: [String] = []
    for entry in try await possiblyLiveIndexEntries(now: now, .onDemand) {
      guard case .success(let record) = try await readPendingConnection(entry.nonce, .onDemand),
        let pending = record, pending.acceptedSenderDid == nil,
        now - pending.createdAt > AppConstants.Invite.inviteKeyTTL.wholeMilliseconds,
        now > pending.answeredUntil || requested.contains(pending.nonce)
      else { continue }
      dids.append(pending.myPairwiseDid)
    }
    return dids
  }

  /// Puts the payment mark on the DID of every invite that can still be answered, when this account
  /// has tokens: a free account that scans one has none to pay with. Nobody waits for it, and what
  /// fails is tried again on the next connection.
  public func markInvites() {
    guard payFunding != nil else { return }
    Task { await markOpenInvites() }
  }

  /// `markInvites`, awaited. It never opens Navia, so a lock ends it quietly. The mailboxes of the
  /// maximum anonymity mode are left out: each is marked on its own link when it is made.
  func markOpenInvites() async {
    guard let payFunding else { return }
    let now = clock.currentTimeMillis
    var open: [OpenInvite] = []
    do {
      for entry in try await possiblyLiveIndexEntries(now: now, .openOnly) {
        guard case .success(let pending?) = try await readPendingConnection(entry.nonce, .openOnly),
          now <= pending.answeredUntil || pending.hasLiveAccept(now: now), !pending.declined,
          try await mailboxes?.wire.carries(pending.myPairwiseDid) != true
        else { continue }
        open.append(
          OpenInvite(
            did: pending.myPairwiseDid, until: pending.writtenToUntil(now: now),
            made: pending.createdAt))
      }
    } catch {
      log.debug("The open invites were not read (\(errorTypeName(error)))")
      return
    }
    if !open.isEmpty { await payFunding.fundInvites(open) }
  }

  public func parkMerge(ourDid: String, peerDid: String, oldChatId: String) async -> Bool {
    let now = clock.currentTimeMillis
    for entry in (try? await possiblyLiveIndexEntries(now: now, .onDemand)) ?? [] {
      guard case .success(let record) = (try? await readPendingConnection(entry.nonce, .onDemand)),
        var pending = record, pending.myPairwiseDid == ourDid,
        pending.acceptedSenderDid == peerDid
      else { continue }
      pending.mergeInto = oldChatId
      let stored = try? await update(
        entry.nonce, value: Self.serializePendingConnection(pending), .onDemand)
      if case .success? = stored { return true }
      return false
    }
    return false
  }

  /// The chat the accept of `nonce` was told to fold into, read before its record is burned, and
  /// done now that the chat is active: the chat that stays, or `conversationId`.
  func foldParkedMerge(nonce: String, conversationId: String, _ mode: NaviaMode) async throws
    -> String
  {
    guard case .success(let record) = try await readPendingConnection(nonce, mode),
      let oldChatId = record?.mergeInto
    else { return conversationId }
    return try await contactVerification.foldInto(folding: conversationId, keeping: oldChatId)
      ?? conversationId
  }

  /// The QR codes still in their 24 hours, or with an accept still to be finished, that were never
  /// exported. A `contact-confirm` proves that its sender read one of them
  /// off this screen.
  public func shownCodes() async -> [ShownCode] {
    let now = clock.currentTimeMillis
    var shown: [ShownCode] = []
    for entry in (try? await possiblyLiveIndexEntries(now: now, .onDemand)) ?? [] {
      guard case .success(let record) = (try? await readPendingConnection(entry.nonce, .onDemand)),
        let pending = record, !pending.isCode, !pending.exported,
        now - pending.createdAt <= AppConstants.Invite.pendingConnectionTTL.wholeMilliseconds
          || pending.hasLiveAccept(now: now)
      else { continue }
      shown.append(ShownCode(nonce: pending.nonce, did: pending.myPairwiseDid))
    }
    return shown
  }

  /// `pendingInviteDids`, but a read that fails ends it with an error instead of leaving the
  /// invite out: a caller that closes what no invite names must not take a live one for none.
  public func pendingInviteDidsOrThrow() async throws -> [String] {
    let now = clock.currentTimeMillis
    try await requireReadableIndex()
    var dids: [String] = []
    for entry in try await possiblyLiveIndexEntries(now: now, .onDemand) {
      guard case .success(let record) = try await readPendingConnection(entry.nonce, .onDemand)
      else {
        throw PendingInviteReadError()
      }
      if let pending = record, pending.isLive(now: now) { dids.append(pending.myPairwiseDid) }
    }
    return distinctTexts(dids)
  }

  /// The records `pendingInviteDidsOrThrow` leaves out: expired and not yet swept by
  /// `sweepExpiredInvites`, so their DIDs may still be bound on the mediator. A read that fails
  /// ends it with an error.
  public func expiredInviteDidsOrThrow() async throws -> [String] {
    let now = clock.currentTimeMillis
    try await requireReadableIndex()
    var dids: [String] = []
    for entry in try await readPendingIndex(.onDemand) {
      guard case .success(let record) = try await readPendingConnection(entry.nonce, .onDemand)
      else {
        throw PendingInviteReadError()
      }
      if let pending = record, !pending.isLive(now: now) { dids.append(pending.myPairwiseDid) }
    }
    return distinctTexts(dids)
  }

  private func requireReadableIndex() async throws {
    guard case .success(let raw) = try await read(Self.pendingIndexKey, .onDemand) else {
      throw PendingInviteReadError()
    }
    if let raw, !AndroidText.isBlank(raw), (try? JSONObject(parsing: raw)) == nil {
      throw PendingInviteReadError()
    }
  }

  /// The index entries whose record may still be live (`PendingConnection.isLive(now:)`), by the
  /// index timestamp alone. An accept is recorded only while its record is unexpired, so a record
  /// whose entry is older than both TTLs together cannot hold a live accept either.
  func possiblyLiveIndexEntries(now: Int64, _ mode: NaviaMode) async throws -> [(
    nonce: String, createdAt: Int64
  )] {
    let bound =
      AppConstants.Invite.pendingRequestTTL.wholeMilliseconds
      + AppConstants.Invite.unconfirmedAcceptTTL.wholeMilliseconds
    return try await readPendingIndex(mode).filter { now - $0.createdAt <= bound }
  }

  /// Also asks for the deleted offer's DID to be advertised again as it now stands: with no
  /// conversation on it, the closing advertise of a revoked invite (`docs/protocols/push.md`,
  /// "Advertise attributes and hints").
  ///
  /// A cancelled caller gets the `CancellationError` as the failure, where Android's throws it.
  public func markExported(nonce: String) async -> Bool {
    do {
      return try await withAcceptLock {
        guard case .success(let read) = try await readPendingConnection(nonce, .onDemand) else {
          return false
        }
        // No record (burned or swept) needs nothing
        guard var pending = read else { return true }
        if pending.exported || pending.acceptedSenderDid != nil { return true }
        pending.exported = true
        let stored = try await update(
          nonce, value: Self.serializePendingConnection(pending), .onDemand)
        if case .success = stored { return true }
        return false
      }
    } catch {
      log.warning("The invite could not be marked as exported (\(errorTypeName(error)))")
      return false
    }
  }

  public func deletePendingConnection(nonce: String) async -> Result<Void, any Error> {
    do {
      var pairwiseDid: String?
      var isQR = false
      if case .success(let pending) = try await readPendingConnection(nonce, .onDemand) {
        pairwiseDid = pending?.myPairwiseDid
        isQR = pending.map { !$0.isCode } ?? false
      }
      let removed = try await removePendingConnection(nonce, .onDemand)
      if case .success = removed {
        if isQR, let pairwiseDid { await dropKnownTags(did: pairwiseDid, nonce: nonce) }
        if let pairwiseDid { mediatorAuthAdvertiser.advertiseLater(pairwiseDid) }
        // A scan of this code stored for the accept prompt can only fail now
        await dropAnsweredInvitations(nonce)
      }
      return removed
    } catch {
      return .failure(error)
    }
  }

  /// `deletePendingConnection`, with the record and the index reached through `mode`.
  func removePendingConnection(_ nonce: String, _ mode: NaviaMode) async throws -> Result<
    Void, any Error
  > {
    if AndroidText.isBlank(nonce) {
      return .failure(KotlinException("Nonce cannot be empty"))
    }

    switch try await remove(nonce, mode) {
    case .success:
      try await unindexPendingConnection(nonce, mode)
      log.debug("Pending connection removed")
      return .success(())
    case .error(let error):
      log.warning("Failed to remove pending connection (\(errorTypeName(error)))")
      return .failure(error)
    case .loading:
      return .failure(KotlinException("Unexpected loading state"))
    }
  }

  /// Removes every pending connection past its time, along with its index entry, except one
  /// holding an accept that can still be finished (`PendingConnection.hasLiveAccept(now:)`): that
  /// scanner may already be live, and `resumeUnconfirmedAccepts` still needs the record. A record
  /// whose read fails is kept too, since it may hold such an accept; a later sweep judges it.
  ///
  /// The Navia store has no "list a category" call, so the repository keeps its own index of
  /// issued nonces. Without it these records accumulate for the life of the install, each one
  /// holding a pairwise DID.
  ///
  /// Skipped while an accept runs. The sweep reads a record, then deletes it; an accept recorded
  /// on it in between (one that passed its expiry check just in time) would be deleted
  /// with it, and never resumed. The next sweep takes it instead.
  ///
  /// Each removed offer's DID goes to `MediatorAdvertising.advertiseLater(_:)`, which sends the
  /// closing advertise on a connection that lists `push/1` and nothing on any other.
  ///
  /// The scanner's own row of an expired connection is left alone: it reads "Expired"
  /// (`Conversation.pendingConnectionState(now:)`) until the user deletes it, so an INVITE-ACCEPT
  /// still queued at the mediator, or an accept this device has yet to finish, finds it.
  public func sweepExpiredInvites() async throws {
    guard acceptLock.tryLock() else {
      log.debug("Accept in progress - pending-connection sweep left for the next one")
      return
    }
    defer { acceptLock.unlock() }
    try await withIndexLock {
      let now = clock.currentTimeMillis
      let entries = try await readPendingIndex(.onDemand)
      if entries.isEmpty { return }

      let ttl = AppConstants.Invite.pendingRequestTTL.wholeMilliseconds
      let pastTtl = entries.filter { now - $0.createdAt > ttl }
      let live = entries.filter { now - $0.createdAt <= ttl }
      if pastTtl.isEmpty { return }

      var expiredDids: [String] = []
      var kept: [(nonce: String, createdAt: Int64)] = []
      var expired: [(nonce: String, createdAt: Int64)] = []
      for entry in pastTtl {
        let keep: Bool
        switch try await readPendingConnection(entry.nonce, .onDemand) {
        case .success(let pending):
          keep = pending?.isLive(now: now) == true
          if !keep, let pending { expiredDids.append(pending.myPairwiseDid) }
        case .failure:
          keep = true
        }
        if keep { kept.append(entry) } else { expired.append(entry) }
      }
      if expired.isEmpty { return }

      for entry in expired {
        _ = try await remove(entry.nonce, .onDemand)
        await dropAnsweredInvitations(entry.nonce)
      }
      try await writePendingIndex(live + kept, .onDemand)
      log.debug("Swept \(expired.count) expired pending connection(s)")
      // An expired invite counts as deleted: its DID is advertised as it now stands, the closing
      // advertise when nothing receives on it (docs/protocols/push.md, "Advertise attributes and
      // hints")
      for did in expiredDids {
        mediatorAuthAdvertiser.advertiseLater(did)
        // The mailbox of an expired invite is over too: closed on the mediator and here
        if let mailboxCloser, await mailboxCloser.isOpenMailbox(did) {
          Task { await mailboxCloser.closeMailbox(ourDid: did, peerDids: []) }
        }
      }
    }
  }

  public func dropUnansweredInvites(since: Int64, receivedOn: @Sendable (String) -> Bool)
    async throws -> [String]
  {
    guard acceptLock.tryLock() else { return [] }
    defer { acceptLock.unlock() }
    let requested = Set(try await pendingInvitationStore.getAll().map(\.inviteId))
    var dropped: [String] = []
    for entry in try await possiblyLiveIndexEntries(now: clock.currentTimeMillis, .onDemand) {
      guard case .success(let read) = try await readPendingConnection(entry.nonce, .onDemand),
        let pending = read, pending.answeredUntil < since, pending.acceptedSenderDid == nil,
        !requested.contains(pending.nonce), receivedOn(pending.myPairwiseDid),
        case .success = try await removePendingConnection(entry.nonce, .onDemand)
      else { continue }
      dropped.append(pending.myPairwiseDid)
      if let mailboxCloser, await mailboxCloser.isOpenMailbox(pending.myPairwiseDid) {
        Task { await mailboxCloser.closeMailbox(ourDid: pending.myPairwiseDid, peerDids: []) }
      }
    }
    return dropped
  }

  public func storePendingInvitation(_ invitation: ConnectionInvitation) async throws -> Bool {
    try await pendingInvitationStore.insert(
      PendingInvitationRecord(
        inviteId: invitation.inviteId, senderDid: invitation.senderDid,
        senderName: invitation.senderName, receiverDid: invitation.receiverDid,
        receivedAt: invitation.timestamp)) != -1
  }

  /// Drops each stored invitation whose record is gone or past its time; one whose record could not
  /// be read stays.
  private func dropUnanswerableInvitations() async throws {
    let now = clock.currentTimeMillis
    for row in try await pendingInvitationStore.getAll() {
      guard case .success(let pending) = try await readPendingConnection(row.inviteId, .onDemand)
      else { continue }
      if pending?.isExpiredFor(row.senderDid, now: now) ?? true {
        _ = try await pendingInvitationStore.delete(
          inviteId: row.inviteId, senderDid: row.senderDid)
      }
    }
  }

  public func observePendingInvitations() -> AsyncThrowingStream<[ConnectionInvitation], any Error>
  {
    let store = pendingInvitationStore
    return AsyncThrowingStream { continuation in
      let reading = Task {
        do {
          try await self.dropUnanswerableInvitations()
          for try await rows in store.observeAll() {
            var invitations: [ConnectionInvitation] = []
            for row in rows {
              // What only the record of a word code knows: the request's note, and that it came to a code
              var code: PendingConnection?
              if case .success(let read) = try await self.readPendingConnection(
                row.inviteId, .onDemand), let read, read.isCode
              {
                code = read
              }
              invitations.append(
                ConnectionInvitation(
                  inviteId: row.inviteId, senderName: row.senderName, senderDid: row.senderDid,
                  receiverDid: row.receiverDid, timestamp: row.receivedAt,
                  note: code?.requestNote, fromCode: code != nil))
            }
            continuation.yield(invitations)
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in reading.cancel() }
    }
  }

  public func removePendingInvitation(inviteId: String, senderDid: String) async throws {
    _ = try await pendingInvitationStore.delete(inviteId: inviteId, senderDid: senderDid)
  }

  /// Removes the pending connection an invite stored under `nonce` and ended without indexing,
  /// with any index entry it got, then closes `pairwiseDid`'s advertise as a deleted invite does
  /// (`MediatorAdvertising.advertiseLater(_:)`). The removal runs in a task of its own, so the
  /// caller's cancellation, which `NaviaRepositoryImpl` answers before any operation, does not
  /// stop it.
  func discardUnindexedPendingConnection(_ nonce: String, pairwiseDid: String) async {
    let removal = Task { try await self.removePendingConnection(nonce, .onDemand) }
    if case .success? = try? await removal.value {
      mediatorAuthAdvertiser.advertiseLater(pairwiseDid)
    }
  }

  /// Adds `nonce` to the index of issued pending connections.
  func indexPendingConnection(_ nonce: String, createdAt: Int64) async throws {
    try await withIndexLock {
      let entries =
        try await readPendingIndex(.onDemand).filter { !KotlinText.equals($0.nonce, nonce) }
        + [(nonce: nonce, createdAt: createdAt)]
      try await writePendingIndex(entries, .onDemand)
    }
  }

  /// Drops `nonce` from the index without touching the record itself.
  private func unindexPendingConnection(_ nonce: String, _ mode: NaviaMode) async throws {
    try await withIndexLock {
      let entries = try await readPendingIndex(mode)
      if !entries.contains(where: { KotlinText.equals($0.nonce, nonce) }) { return }
      try await writePendingIndex(
        entries.filter { !KotlinText.equals($0.nonce, nonce) }, mode)
    }
  }

  private func readPendingIndex(_ mode: NaviaMode) async throws -> [(
    nonce: String, createdAt: Int64
  )] {
    guard case .success(let raw?) = try await read(Self.pendingIndexKey, mode),
      !AndroidText.isBlank(raw)
    else { return [] }

    guard let index = try? JSONObject(parsing: raw) else {
      log.warning("Pending-connection index is not readable JSON")
      return []
    }
    guard let array = index.optJSONArray(Self.fieldEntries) else { return [] }
    return (0..<array.count).compactMap { position in
      guard let entry = array.optJSONObject(position) else { return nil }
      let entryNonce = entry.optString(Self.fieldNonce)
      if AndroidText.isBlank(entryNonce) { return nil }
      return (nonce: entryNonce, createdAt: entry.optLong(Self.fieldTimestamp, fallback: 0))
    }
  }

  private func writePendingIndex(
    _ entries: [(nonce: String, createdAt: Int64)], _ mode: NaviaMode
  ) async throws {
    var array = JSONArray()
    for entry in entries {
      var item = JSONObject()
      item.put(Self.fieldNonce, entry.nonce)
      item.put(Self.fieldTimestamp, entry.createdAt)
      array.put(.object(item))
    }
    var payload = JSONObject()
    payload.put(Self.fieldEntries, array)
    let text = Self.text(of: payload)

    // The store separates insert from update, so upsert means trying the update first.
    guard case .success = try await update(Self.pendingIndexKey, value: text, mode) else {
      _ = try await insert(Self.pendingIndexKey, value: text, mode)
      return
    }
  }

  /// Parses a stored pending-connection record. A record missing the DID is treated as unusable
  /// rather than partially trusted.
  private func parsePendingConnection(_ raw: String, nonce: String) -> PendingConnection? {
    guard let json = try? JSONObject(parsing: raw) else {
      log.warning("Stored pending connection is not readable JSON")
      return nil
    }
    let pairwiseDid = json.optString(Self.fieldMyPairwiseDid)
    if AndroidText.isBlank(pairwiseDid) {
      log.warning("Stored pending connection has no pairwise DID")
      return nil
    }
    return PendingConnection(
      myPairwiseDid: pairwiseDid,
      myServerDid: json.optString(Self.fieldMyServerDid),
      nonce: Self.ifBlank(json.optString(Self.fieldNonce), nonce),
      contactName: json.optString(Self.fieldContactName),
      createdAt: json.optLong(Self.fieldTimestamp, fallback: 0),
      acceptedSenderDid: Self.nilIfBlank(json.optString(Self.fieldAcceptedSenderDid)),
      acceptedSenderName: Self.nilIfBlank(json.optString(Self.fieldAcceptedSenderName)),
      acceptedAt: json.has(Self.fieldAcceptedAt) ? json.optLong(Self.fieldAcceptedAt) : nil,
      exported: json.optBoolean(Self.fieldExported, fallback: false),
      kind: json.optString(Self.fieldKind) == "code" ? .code : .qr,
      expiresAt: json.optLong(Self.fieldExpiresAt, fallback: 0),
      slotId: Self.nilIfBlank(json.optString(Self.fieldSlotId)),
      requestedBy: Self.nilIfBlank(json.optString(Self.fieldRequestedBy)),
      requestNote: Self.nilIfBlank(json.optString(Self.fieldRequestNote)),
      declined: json.optBoolean(Self.fieldDeclined, fallback: false),
      pairSecret: Self.nilIfBlank(json.optString(Self.fieldPairSecret)),
      mergeInto: Self.nilIfBlank(json.optString(Self.fieldMergeInto)))
  }

  /// The stored form of `pending`, as `parsePendingConnection` reads it back.
  static func serializePendingConnection(_ pending: PendingConnection) -> String {
    var json = JSONObject()
    json.put(fieldMyPairwiseDid, pending.myPairwiseDid)
    json.put(fieldMyServerDid, pending.myServerDid)
    json.put(fieldNonce, pending.nonce)
    json.put(fieldContactName, pending.contactName)
    json.put(fieldTimestamp, pending.createdAt)
    if let acceptedSenderDid = pending.acceptedSenderDid {
      json.put(fieldAcceptedSenderDid, acceptedSenderDid)
    }
    if let acceptedSenderName = pending.acceptedSenderName {
      json.put(fieldAcceptedSenderName, acceptedSenderName)
    }
    if let acceptedAt = pending.acceptedAt { json.put(fieldAcceptedAt, acceptedAt) }
    if pending.exported { json.put(fieldExported, true) }
    if pending.isCode { json.put(fieldKind, "code") }
    if pending.expiresAt != 0 { json.put(fieldExpiresAt, pending.expiresAt) }
    if let slotId = pending.slotId { json.put(fieldSlotId, slotId) }
    if let requestedBy = pending.requestedBy { json.put(fieldRequestedBy, requestedBy) }
    if let requestNote = pending.requestNote { json.put(fieldRequestNote, requestNote) }
    if pending.declined { json.put(fieldDeclined, true) }
    if let pairSecret = pending.pairSecret { json.put(fieldPairSecret, pairSecret) }
    if let mergeInto = pending.mergeInto { json.put(fieldMergeInto, mergeInto) }
    return text(of: json)
  }

  /// Kotlin's `text.ifBlank { fallback }`.
  private static func ifBlank(_ text: String, _ fallback: String) -> String {
    AndroidText.isBlank(text) ? fallback : text
  }

  /// Kotlin's `text.ifBlank { null }`.
  private static func nilIfBlank(_ text: String) -> String? {
    AndroidText.isBlank(text) ? nil : text
  }

  /// The text of `json`, which holds strings, integers and objects of them only and so always has
  /// one.
  static func text(of json: JSONObject) -> String {
    json.serialized() ?? ""
  }
}

/// The pending invites could not be read, so which DIDs they hold is not known.
struct PendingInviteReadError: Error {}
