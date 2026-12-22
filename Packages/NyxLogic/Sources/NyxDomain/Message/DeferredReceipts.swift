import os

/// Delivered receipts whose sender DID matched no conversation when they arrived, held until the
/// whistle accept that binds that DID has landed (`docs/protocols/whistles.md`, "Messages, receipts
/// and the ratchet"): nyx-android's `DeferredReceipts`.
///
/// An operator's browser sends the receipt for a whistle's first message from the per-thread DID,
/// once it has stored the message the source sent after the accept that introduces that DID.
/// Frames are applied in arrival order, which covers the ordinary case. The mediator can still hand
/// the two over the other way round: it keeps re-delivering into a stale half-open socket of the
/// same user, so the accept can reach this device minutes after the receipt. Until the accept
/// rebinds the organisation participant, the thread DID resolves to no conversation, and a receipt
/// that is simply dropped leaves the first message at a single tick for good. `IncomingDeliveredReceiptHandler` holds such a receipt here
/// instead, and the whistle handler has it replayed once the accept is in.
///
/// A held receipt keeps exactly the authority it arrived with. Only a receipt Navia reported
/// authenticated, carrying usable ids, is held, and the replay resolves its sender afresh and runs
/// every check a receipt arriving after the accept meets. What is held is therefore what the same
/// DID could confirm by sending the receipt again later.
///
/// The holder is bounded, because any DID that knows ours can send receipts: `maxDids` sender
/// DIDs, the least recently deferred evicted first, and `maxIdsPerDid` distinct ids per DID, the
/// earliest kept (the handler keeps the first ids of an oversized receipt the same way). Every id
/// meets `docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle", so one is at
/// most `MessageId.maxChars` characters and the whole holder stays within about a million
/// characters of ids. A sender DID longer than `maxDidChars` is not held at all (the gateway
/// accepts an `open` whose `from` is at most 2 048 bytes, `docs/protocols/whistles.md`, "Messages,
/// receipts and the ratchet", and a genuine `did:peer:2` thread DID is a few hundred characters),
/// so the keys are bounded as well. A flood from many DIDs can push a genuine receipt out; that
/// costs its tick and nothing more.
///
/// In memory only. The receipt frame is ACKed at the mediator when it is held, so a process death
/// between the receipt and the accept loses it, and the first message stays at a single tick: the same
/// outcome an early receipt had before this holder existed.
///
/// Sender DIDs are told apart by their code units, as Android's map keys are.
public final class DeferredReceipts: Sendable {
  /// Upper bound on sender DIDs with ids held.
  static let maxDids = 32

  /// Upper bound on distinct ids held for one sender DID, the handler's per-receipt cap.
  static let maxIdsPerDid = 256

  /// Longest sender DID held, in UTF-16 code units: the gateway's bound on an `open`'s `from`.
  static let maxDidChars = 2_048

  private struct State {
    /// The sender DIDs with ids held, in deferral order: `defer` moves its DID to the end, so the
    /// first is always the least recently deferred one and the next to go.
    var order: [CodeUnitKey] = []
    /// The ids held for each DID in `order`, in the order they were first held.
    var heldByDid: [CodeUnitKey: [String]] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// How many sender DIDs currently have ids held.
  var size: Int { state.withLock { $0.heldByDid.count } }

  /// Holds `ids` under `from`, merged with anything already held for that DID and de-duplicated.
  ///
  /// The handler passes only ids that meet `docs/protocols/whistles.md`, "Transport: one socket
  /// over Tor per whistle"; the filter runs here again so the memory bound holds whoever the caller
  /// is.
  public func `defer`(_ from: String, ids: [String]) {
    if from.isBlank || from.kotlinLength > Self.maxDidChars { return }
    let usable = ids.filter(MessageId.isValid)
    if usable.isEmpty { return }

    let key = CodeUnitKey(from)
    state.withLock { state in
      var held = state.heldByDid.removeValue(forKey: key) ?? []
      state.order.removeAll { $0 == key }
      var seen = Set(held.map(CodeUnitKey.init))
      for id in usable {
        if held.count >= Self.maxIdsPerDid { break }
        if seen.insert(CodeUnitKey(id)).inserted { held.append(id) }
      }
      state.heldByDid[key] = held
      state.order.append(key)

      while state.order.count > Self.maxDids {
        let evicted = state.order.removeFirst()
        state.heldByDid[evicted] = nil
      }
    }
  }

  /// Removes and returns the ids held under `from`, in the order they were first held.
  public func take(_ from: String) -> [String] {
    let key = CodeUnitKey(from)
    return state.withLock { state in
      guard let held = state.heldByDid.removeValue(forKey: key) else { return [] }
      state.order.removeAll { $0 == key }
      return held
    }
  }
}
