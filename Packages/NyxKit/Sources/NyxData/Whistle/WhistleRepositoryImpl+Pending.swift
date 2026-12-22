import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxSecurity
import os

/// The records of whistles opened and not yet accepted, and their indexes.
extension WhistleRepositoryImpl {
  /// Records `{whistle DID, organisation, opener DID, nonce, conversation}` under the whistle
  /// category in the Navia secure store, keyed by nonce.
  ///
  /// Mirrors the pending-connection handling in the invite flow, including its index: the store
  /// has no "list a category" call, so the repository keeps its own list of issued nonces and
  /// sweeps the expired ones. Each record holds a pairwise DID, so leaving them to accumulate for
  /// the life of the install is exactly what this feature cannot afford.
  func storePendingWhistle(
    nonce: String, whistleDid: String, openerDid: String, orgId: String, conversationId: String,
    createdAt: Int64, openId: String
  ) async throws -> Bool {
    try await sweepExpiredPendingWhistles()

    let payload = Self.payload(
      of: PendingWhistle(
        whistleDid: whistleDid, orgId: orgId, openerDid: openerDid, conversationId: conversationId,
        createdAt: createdAt, nonce: nonce, openId: openId, openConfirmed: false))

    let stored = await naviaRepository.storeSecureData(
      category: Self.pendingWhistlesCategory, key: nonce, value: try Self.text(of: payload))
    guard case .success = stored else {
      log.error("Could not store the pending whistle")
      return false
    }
    do {
      try await indexPendingWhistle(nonce, createdAt: createdAt)
    } catch {
      // A record no index lists is one the sweep never reaches: a cancellation while this waits
      // for the index lock, above all. It goes before the caller sees the error, so every record
      // in the store stays one the sweep can find. Navia's store does not stop for a
      // cancellation, so the removal runs even then.
      _ = await naviaRepository.removeSecureData(
        category: Self.pendingWhistlesCategory, key: nonce)
      throw error
    }
    return true
  }

  /// The pending record stored under `nonce`, or nil when there is none or it is unusable. A
  /// store that could not be read is nil as well, unless `failOnUnreadable`: then it is thrown, for
  /// the inbound accept, which must not take a failed read for an unknown nonce and settle the
  /// frame unjudged.
  func readPendingWhistle(_ nonce: String, failOnUnreadable: Bool = false) async throws
    -> PendingWhistle?
  {
    if AndroidText.isBlank(nonce) || KotlinText.equals(nonce, Self.pendingIndexKey) { return nil }

    let raw: String?
    switch await naviaRepository.getSecureData(category: Self.pendingWhistlesCategory, key: nonce)
    {
    case .success(let value): raw = value
    case .error(let error): if failOnUnreadable { throw error } else { raw = nil }
    case .loading:
      if failOnUnreadable { throw AppError.unknownError(message: "Unexpected loading state") }
      raw = nil
    }
    guard let raw, !AndroidText.isBlank(raw) else { return nil }

    let json: JSONObject
    do {
      json = try JSONObject(parsing: raw)
    } catch {
      log.warning("Stored pending whistle is not readable JSON")
      return nil
    }
    guard let whistleDid = json.optNonEmptyString(Self.fieldWhistleDid),
      let orgId = json.optNonEmptyString(Self.fieldOrgID),
      let openerDid = json.optNonEmptyString(Self.fieldOpenerDid)
    else { return nil }
    return PendingWhistle(
      whistleDid: whistleDid,
      orgId: orgId,
      openerDid: openerDid,
      conversationId: json.optNonEmptyString(Self.fieldConversationID),
      createdAt: json.optLong(Self.fieldCreatedAt, fallback: 0),
      nonce: nonce,
      // A record written before the open was replayed has no id of its own: its nonce stands in
      openId: json.optNonEmptyString(Self.fieldOpenID) ?? nonce,
      openConfirmed: json.optBoolean(Self.fieldOpenConfirmed, fallback: false),
      busyUntilAt: json.optLong(Self.fieldBusyUntilAt, fallback: 0),
      busyResends: Int(json.optLong(Self.fieldBusyResends, fallback: 0)))
  }

  private static func payload(of pending: PendingWhistle) -> JSONObject {
    var payload = JSONObject()
    payload.put(fieldWhistleDid, pending.whistleDid)
    payload.put(fieldOrgID, pending.orgId)
    payload.put(fieldOpenerDid, pending.openerDid)
    payload.put(fieldNonce, pending.nonce)
    if let conversationId = pending.conversationId {
      payload.put(fieldConversationID, conversationId)
    }
    payload.put(fieldCreatedAt, pending.createdAt)
    payload.put(fieldOpenID, pending.openId)
    payload.put(fieldOpenConfirmed, pending.openConfirmed)
    payload.put(fieldBusyUntilAt, pending.busyUntilAt)
    payload.put(fieldBusyResends, Int64(pending.busyResends))
    return payload
  }

  /// The pending record of `whistleDid`, or nil when there is none.
  func pendingByWhistleDid(_ whistleDid: String) async throws -> PendingWhistle? {
    try await sweepExpiredPendingWhistles()
    let nonces = try await pendingIndexLock.withLock { await readPendingIndex().map(\.nonce) }
    for nonce in nonces {
      if let pending = try await readPendingWhistle(nonce),
        KotlinText.equals(pending.whistleDid, whistleDid)
      {
        return pending
      }
    }
    return nil
  }

  /// Reads the record under `nonce` afresh, applies `change` and writes it back, under the lock
  /// of the pending index so two changes never overwrite each other.
  ///
  /// - Returns: the record as written, or nil when there is none or it could not be written.
  func changePendingWhistle(_ nonce: String, _ change: (inout PendingWhistle) -> Void) async throws
    -> PendingWhistle?
  {
    try await pendingIndexLock.withLock {
      guard var pending = try await readPendingWhistle(nonce) else { return nil }
      change(&pending)
      let updated = await naviaRepository.updateSecureData(
        category: Self.pendingWhistlesCategory, key: nonce,
        value: try Self.text(of: Self.payload(of: pending)))
      guard case .success = updated else {
        log.warning("Could not update the pending whistle")
        return nil
      }
      return pending
    }
  }

  /// The pending record of the whistle `conversationId`, or nil when there is none.
  func pendingByConversationId(_ conversationId: String) async throws -> PendingWhistle? {
    let nonces = try await pendingIndexLock.withLock { await readPendingIndex().map(\.nonce) }
    for nonce in nonces {
      if let pending = try await readPendingWhistle(nonce),
        KotlinText.equals(pending.conversationId ?? "", conversationId)
      {
        return pending
      }
    }
    return nil
  }

  /// Whether the conversation of `pending` still waits for its accept.
  func isPendingWhistleConversation(_ pending: PendingWhistle) async throws -> Bool {
    guard let conversation = try await resolveConversation(pending) else { return false }
    return conversation.type == .whistle && conversation.status == .pending
  }

  func deletePendingWhistle(_ nonce: String) async throws {
    _ = await naviaRepository.removeSecureData(category: Self.pendingWhistlesCategory, key: nonce)
    try await unindexPendingWhistle(nonce)
    // The banner that waits on a `busy` answer ends with the record
    busyChanges.value += 1
  }

  /// Deletes the pending record of `whistleDid`, if there is one; the index is keyed by nonce.
  ///
  /// The nonces are read under `pendingIndexLock` and the lock is released before any record is
  /// read or deleted: the lock is not re-entrant, and the deletes take it themselves.
  func deletePendingByWhistleDid(_ whistleDid: String) async throws {
    let nonces = try await pendingIndexLock.withLock { await readPendingIndex().map(\.nonce) }
    for nonce in nonces {
      if let pending = try await readPendingWhistle(nonce),
        KotlinText.equals(pending.whistleDid, whistleDid)
      {
        try await deletePendingWhistle(nonce)
      }
    }
  }

  /// A DID of the server's side, which never names a whistle thread: the mediator's configured DID
  /// or the one this device's own socket authenticates with.
  ///
  /// - Throws: when the device's own DID cannot be read, as it cannot while the data keys are
  ///   closed: no thread DID is accepted then.
  func isServerDid(_ did: String) async throws -> Bool {
    if KotlinText.equals(did, mediatorDID) { return true }
    guard let own = try await mediatorDidRepository.getOwnMediatorDid() else { return false }
    return KotlinText.equals(did, own)
  }

  /// Drops every pending record past its TTL, index entry included.
  ///
  /// Held under `pendingIndexLock` for the whole read-partition-write, not just the write: a store
  /// landing between the read and the write would otherwise be erased by the `live` list this
  /// computed before that nonce existed.
  func sweepExpiredPendingWhistles() async throws {
    try await pendingIndexLock.withLock {
      let now = clock.currentTimeMillis
      let entries = await readPendingIndex()
      if entries.isEmpty { return }

      let expired = entries.filter { now - $0.createdAt > Self.pendingWhistleTTLMillis }
      if expired.isEmpty { return }
      let live = entries.filter { !(now - $0.createdAt > Self.pendingWhistleTTLMillis) }

      for entry in expired {
        _ = await naviaRepository.removeSecureData(
          category: Self.pendingWhistlesCategory, key: entry.nonce)
      }
      try await writePendingIndex(live)
      log.debug("Swept \(expired.count) expired pending whistle(s)")
    }
  }

  private func indexPendingWhistle(_ nonce: String, createdAt: Int64) async throws {
    try await pendingIndexLock.withLock {
      let entries =
        await readPendingIndex().filter { !KotlinText.equals($0.nonce, nonce) }
        + [IndexEntry(nonce: nonce, createdAt: createdAt)]
      try await writePendingIndex(entries)
    }
  }

  private func unindexPendingWhistle(_ nonce: String) async throws {
    try await pendingIndexLock.withLock {
      let entries = await readPendingIndex()
      if !entries.contains(where: { KotlinText.equals($0.nonce, nonce) }) { return }
      try await writePendingIndex(entries.filter { !KotlinText.equals($0.nonce, nonce) })
    }
  }

  private func readPendingIndex() async -> [IndexEntry] {
    let raw: String?
    if case .success(let value) = await naviaRepository.getSecureData(
      category: Self.pendingWhistlesCategory, key: Self.pendingIndexKey)
    {
      raw = value
    } else {
      raw = nil
    }
    guard let raw, !AndroidText.isBlank(raw) else { return [] }

    let index: JSONObject
    do {
      index = try JSONObject(parsing: raw)
    } catch {
      log.warning("Pending-whistle index is not readable JSON")
      return []
    }
    guard let array = index.optJSONArray(Self.fieldEntries) else { return [] }
    return (0..<array.count).compactMap { position in
      guard let entry = array.optJSONObject(position),
        let entryNonce = entry.optNonEmptyString(Self.fieldNonce)
      else { return nil }
      return IndexEntry(
        nonce: entryNonce, createdAt: entry.optLong(Self.fieldCreatedAt, fallback: 0))
    }
  }

  private func writePendingIndex(_ entries: [IndexEntry]) async throws {
    var array = JSONArray()
    for entry in entries {
      var object = JSONObject()
      object.put(Self.fieldNonce, entry.nonce)
      object.put(Self.fieldCreatedAt, entry.createdAt)
      array.put(.object(object))
    }
    var payload = JSONObject()
    payload.put(Self.fieldEntries, array)
    let text = try Self.text(of: payload)

    // The store separates insert from update, so upsert means trying the update first.
    let updated = await naviaRepository.updateSecureData(
      category: Self.pendingWhistlesCategory, key: Self.pendingIndexKey, value: text)
    if case .success = updated { return }
    _ = await naviaRepository.storeSecureData(
      category: Self.pendingWhistlesCategory, key: Self.pendingIndexKey, value: text)
  }
}
