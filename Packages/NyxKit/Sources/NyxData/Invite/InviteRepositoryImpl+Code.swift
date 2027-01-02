import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol

/// One-time word codes (`docs/protocols/word-codes.md`): nyx-android's `createInviteCode`,
/// `revokeInviteCode`, `recordCodeRequest`, `declineCodeRequest` and `takeInviteCode`.
extension InviteRepositoryImpl {
  private static let codeSaltBytes = 16

  /// Key of the record of the code shown last, inside `pendingConnectionsCategory`.
  static let lastShownCodeKey = "__last_shown_code"
  /// Key of the record of slots whose drop did not reach the mediator.
  static let slotDropsKey = "__slot_drops"

  /// A fresh invite DID with its sealed invite put in a mediator slot, and a pending record of
  /// kind code. The slot, not the prekey directory, carries the ML-KEM key: it lives as long as the
  /// code does. At the cap of live codes the oldest one nobody requested is revoked first; with
  /// none to revoke the answer carries `InviteCodeLimitError`.
  public func createInviteCode() async -> AppResult<InviteCode> {
    do {
      log.debug("Creating a one-time code")
      // The slot's mediator is the one of the invite's own link; with mailboxes only the put knows
      // whether it is listed
      guard mailboxes?.anonymity.isOn == true || slotDirectory.listed() else {
        return .error(
          .generalError(
            message: "The invite key could not be stored",
            cause: InviteKeyUnavailableError(permanent: true)))
      }

      await retrySlotDrops()
      guard try await makeRoomForCode() else { return .error(Self.limitError) }

      let prepared: PreparedInvite
      switch try await prepareInvite() {
      case .success(let made): prepared = made
      case .failure(let error): return .error(error)
      }
      let nonce = try generateSecureNonce()
      let sealed: SealedCode
      do {
        var salt = Data(try randomBytes(Self.codeSaltBytes))
        defer { salt.wipeBytes() }
        guard
          var payload = InviteCodePayload.encode(
            did: prepared.did, nonce: nonce, bundle: prepared.bundle, salt: salt)
        else {
          await withdraw(prepared.did)
          return .error(.generalError(message: "The invite is too long for a code"))
        }
        defer { payload.wipeBytes() }
        guard let made = try await slotCodec.seal(payload) else {
          await withdraw(prepared.did)
          return .error(.generalError(message: "The invite is too long for a code"))
        }
        sealed = made
      } catch {
        await withdraw(prepared.did)
        throw error
      }

      // From the put on, a cancelled caller must not leave a slot with no record or a record with
      // no slot: the rest runs in a task of its own
      let outcome = await Task {
        await self.putAndRecord(prepared, sealed: sealed, nonce: nonce)
      }.value
      guard case .success = outcome else {
        if case .error(let error) = outcome { return .error(error) }
        return .error(.generalError(message: "The slot was not stored"))
      }
      markInvites()
      return .success(InviteCode(nonce: nonce, words: wordCode.words(of: sealed.code)))
    } catch {
      if !(error is CancellationError) {
        log.error("Failed to create a one-time code (\(errorTypeName(error)))")
      }
      return .error(error.toAppError())
    }
  }

  /// The put of `sealed`, the record and its index entry, and the mark of the code as the one
  /// shown last. Any failure takes back what was done: the slot dropped (kept to drop again when
  /// the mediator could not be reached), the record removed and the DID closed.
  private func putAndRecord(_ prepared: PreparedInvite, sealed: SealedCode, nonce: String) async
    -> AppResult<Void>
  {
    let did = prepared.did
    do {
      let put = try await slotDirectory.put(
        did: did, id: sealed.id, blob: sealed.blob, open: false,
        ttl: AppConstants.Invite.codeTTL)
      guard case .ok = put else {
        await withdraw(did)
        if case .rateLimited = put { return .error(Self.limitError) }
        return .error(.generalError(message: "The slot was not stored"))
      }
      let now = clock.currentTimeMillis
      let record = PendingConnection(
        myPairwiseDid: did, myServerDid: prepared.serverDid, nonce: nonce, contactName: "",
        createdAt: now, kind: .code,
        expiresAt: now + AppConstants.Invite.codeTTL.wholeMilliseconds, slotId: sealed.id,
        pairSecret: Base64Url.encode(try randomBytes(ContactFingerprint.pairSecretBytes)))
      let stored = try await naviaRepository.storeSecureData(
        category: Self.pendingConnectionsCategory, key: nonce,
        value: Self.serializePendingConnection(record)
      ).rethrowingCancellation()
      guard case .success = stored else {
        await dropOrKeep(did: did, id: sealed.id)
        await withdraw(did)
        return .error(.generalError(message: "Failed to store pending connection"))
      }
      do {
        try await indexPendingConnection(nonce, createdAt: now)
      } catch {
        await dropOrKeep(did: did, id: sealed.id)
        await discardUnindexedPendingConnection(nonce, pairwiseDid: did)
        await withdraw(did)
        return .error(error.toAppError())
      }
      await rememberShownCode(nonce)
      return .success(())
    } catch {
      await dropOrKeep(did: did, id: sealed.id)
      await withdraw(did)
      return .error(error.toAppError())
    }
  }

  private static var limitError: AppError {
    .generalError(message: "Too many live codes", cause: InviteCodeLimitError())
  }

  /// Revokes the oldest code nobody has requested while the account is at the cap of live codes.
  /// The cap counts what the mediator counts: every code still inside its 24 hours, requested or
  /// declined too, and each slot whose drop is still owed. False at the cap with nothing left to
  /// revoke; a revoke that did not go through lets the put try, which the mediator answers.
  private func makeRoomForCode() async throws -> Bool {
    let now = clock.currentTimeMillis
    var live: [PendingConnection] = []
    for entry in try await possiblyLiveIndexEntries(now: now, .onDemand) {
      guard case .success(let read) = try await readPendingConnection(entry.nonce, .onDemand),
        let pending = read, pending.isCode, pending.expiresAt > now
      else { continue }
      live.append(pending)
    }
    live.sort { $0.createdAt < $1.createdAt }
    let recorded = Set(live.compactMap(\.slotId))
    var held =
      live.count
      + (await readSlotDrops()).filter { $0.until > now && !recorded.contains($0.id) }.count
    var revocable = live.filter { $0.requestedBy == nil && !$0.declined }
    while held >= AppConstants.Invite.maxLiveCodes {
      guard !revocable.isEmpty else { return false }
      guard await revokeInviteCode(nonce: revocable.removeFirst().nonce) else { return true }
      held -= 1
    }
    return true
  }

  /// Drops the slot of the code carrying `nonce`, removes its record and closes its DID. A slot
  /// that is gone already counts as dropped; one that could not be reached is kept in a list and
  /// dropped again on a later connect.
  func revokeInviteCode(nonce: String) async -> Bool {
    do {
      guard case .success(let read) = try await readPendingConnection(nonce, .onDemand),
        let pending = read, pending.isCode
      else { return true }
      var dropped = true
      if let slotId = pending.slotId {
        switch try await slotDirectory.drop(did: pending.myPairwiseDid, id: slotId) {
        case .ok: break
        case .failed(permanent: true): dropped = false
        default:
          dropped = false
          await keepSlotDrop(did: pending.myPairwiseDid, id: slotId, until: pending.expiresAt)
        }
      }
      guard case .success = await deletePendingConnection(nonce: nonce) else { return false }
      // A mailbox is closed with its slot; while the drop is still owed its DID stays open
      if dropped, pending.requestedBy == nil { await withdraw(pending.myPairwiseDid) }
      return dropped
    } catch {
      return false
    }
  }

  /// Revokes the code shown last, which is recorded by its nonce so that it outlives the screen
  /// and the process. A code somebody has requested is left: its slot is taken already, and its
  /// record is what the owner's answer needs.
  public func revokeShownInviteCode() async -> Bool {
    do {
      guard case .success(let raw) = try await read(Self.lastShownCodeKey, .onDemand),
        let nonce = raw, !nonce.isEmpty
      else { return true }
      if case .success(let read) = try await readPendingConnection(nonce, .onDemand),
        let pending = read, pending.requestedBy != nil
      {
        _ = try await remove(Self.lastShownCodeKey, .onDemand)
        return true
      }
      let revoked = await revokeInviteCode(nonce: nonce)
      if case .success(.none) = try await readPendingConnection(nonce, .onDemand) {
        _ = try await remove(Self.lastShownCodeKey, .onDemand)
      }
      return revoked
    } catch {
      return false
    }
  }

  private func rememberShownCode(_ nonce: String) async {
    do {
      if case .success = try await update(Self.lastShownCodeKey, value: nonce, .onDemand) { return }
      _ = try await insert(Self.lastShownCodeKey, value: nonce, .onDemand)
    } catch {
      log.warning("The shown code could not be recorded (\(errorTypeName(error)))")
    }
  }

  // MARK: - Slots that could not be dropped

  private struct SlotDrop: Sendable, Equatable {
    let did: String
    let id: String
    let until: Int64
  }

  /// Drops the slot, or keeps it in the list to drop again when the mediator did not answer.
  func dropOrKeep(did: String, id: String) async {
    switch try? await slotDirectory.drop(did: did, id: id) {
    case .ok?, .failed(permanent: true)?: return
    default: break
    }
    await keepSlotDrop(
      did: did, id: id,
      until: clock.currentTimeMillis + AppConstants.Invite.codeTTL.wholeMilliseconds)
  }

  private func keepSlotDrop(did: String, id: String, until: Int64) async {
    do {
      try await withIndexLock {
        var drops = await readSlotDrops()
        if drops.contains(where: { $0.id == id }) { return }
        drops.append(SlotDrop(did: did, id: id, until: until))
        await writeSlotDrops(drops)
      }
    } catch {
      log.warning("A slot to drop could not be recorded (\(errorTypeName(error)))")
    }
  }

  /// Asks the mediator again for each slot whose drop failed, while the slot could still be live.
  func retrySlotDrops() async {
    let now = clock.currentTimeMillis
    var done: [String] = []
    for drop in await readSlotDrops() {
      if drop.until <= now {
        done.append(drop.id)
        continue
      }
      switch try? await slotDirectory.drop(did: drop.did, id: drop.id) {
      case .ok?, .failed(permanent: true)?: done.append(drop.id)
      default: break
      }
    }
    if done.isEmpty { return }
    _ = try? await withIndexLock {
      await writeSlotDrops(await readSlotDrops().filter { !done.contains($0.id) })
    }
  }

  private func readSlotDrops() async -> [SlotDrop] {
    guard case .success(let raw?) = try? await read(Self.slotDropsKey, .onDemand),
      let json = try? JSONObject(parsing: raw), let array = json.optJSONArray("drops")
    else { return [] }
    return (0..<array.count).compactMap { position in
      guard let entry = array.optJSONObject(position) else { return nil }
      let did = entry.optString("did")
      let id = entry.optString("id")
      if did.isEmpty || id.isEmpty { return nil }
      return SlotDrop(did: did, id: id, until: entry.optLong("until", fallback: 0))
    }
  }

  private func writeSlotDrops(_ drops: [SlotDrop]) async {
    var array = JSONArray()
    for drop in drops {
      var item = JSONObject()
      item.put("did", drop.did)
      item.put("id", drop.id)
      item.put("until", drop.until)
      array.put(.object(item))
    }
    var payload = JSONObject()
    payload.put("drops", array)
    let text = Self.text(of: payload)
    if case .success? = try? await update(Self.slotDropsKey, value: text, .onDemand) { return }
    _ = try? await insert(Self.slotDropsKey, value: text, .onDemand)
  }

  /// Records the first request that came to the code: its sender and note. A code already
  /// requested keeps its first requester.
  ///
  /// - Returns: whether `senderDid` is the requester the code answers: the first one, or the one
  ///   already recorded.
  /// - Throws: `AppError` when the store could not be read or written. That refuses nobody: the
  ///   frame that carries the request stays with the mediator and is handled again.
  public func recordCodeRequest(nonce: String, senderDid: String, note: String?) async throws
    -> Bool
  {
    try await withAcceptLock {
      guard var pending = try await readPendingConnection(nonce, .onDemand).get(), pending.isCode,
        !pending.declined
      else { return false }
      if let requestedBy = pending.requestedBy { return requestedBy == senderDid }
      pending.requestedBy = senderDid
      pending.requestNote = note
      switch try await update(
        nonce, value: Self.serializePendingConnection(pending), .onDemand)
      {
      case .success: return true
      case .error(let error): throw error
      case .loading: throw AppError.generalError(message: "Unexpected loading state")
      }
    }
  }

  /// The owner declined the request: the code answers no one, and nothing is sent.
  public func declineCodeRequest(nonce: String) async throws {
    try await withAcceptLock {
      guard case .success(let read) = try await readPendingConnection(nonce, .onDemand),
        var pending = read, pending.isCode
      else { return }
      pending.declined = true
      _ = try await update(nonce, value: Self.serializePendingConnection(pending), .onDemand)
    }
  }

  /// Reads the slot `code` names from our own DID `via`, opens the invite and checks it. The same
  /// `claim` asks again after any failure and gets the same blob for a while, so a retry loses
  /// nothing. Nothing thrown, Argon2 running out of memory included, reaches the caller: it is
  /// `.unavailable`, and nothing says the code is bad.
  public func takeInviteCode(_ code: Data, via: String, claim: Data) async -> CodeTake {
    do {
      var keys = try await slotCodec.locate(code)
      defer { keys.wipe() }
      switch try await slotDirectory.take(id: keys.id, claim: claim, via: via) {
      case .ok(let blob):
        guard var opened = try await slotCodec.open(code: code, keys: keys, blob: blob)
        else { return .invalid }
        defer { opened.wipeBytes() }
        guard let payload = InviteCodePayload.parse(opened) else { return .invalid }
        return .taken(did: payload.did, nonce: payload.nonce, keys: payload.keys, kem: payload.kem)
      case .gone: return .invalid
      case .rateLimited(let retryAfter): return .rateLimited(retryAfterSeconds: retryAfter)
      case .failed: return .unavailable
      }
    } catch {
      return .unavailable
    }
  }

  public func withdrawInviteDid(_ did: String) async {
    await withdraw(did)
  }

  /// `did` is no longer wanted: its closing advertise is sent, and a mailbox is closed on the
  /// mediator.
  func withdraw(_ did: String) async {
    mediatorAuthAdvertiser.advertiseLater(did)
    if let mailboxCloser, await mailboxCloser.isOpenMailbox(did) {
      Task { await mailboxCloser.closeMailbox(ourDid: did, peerDids: []) }
    }
  }
}
