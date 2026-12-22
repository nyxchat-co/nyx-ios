import Foundation
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// Parks a spare bundle of one of our DIDs with a peer root (navia's `docs/protocol.md`, 7.6): a
/// fresh one-time key pair is minted for `ourDid`, remembered as the spare of the pair and queued
/// as a quiet `spare` row, so it goes behind the next frame to the peer and never alone. The peer's
/// main device hands it to a device it links, which starts its session from it with no round
/// trip.
public struct SpareParker: Sendable {
  private let store: DeviceStore
  private let ratchet: @Sendable () -> RatchetService
  private let outbox: @Sendable () -> ControlOutboxRepositoryImpl
  private let clock: any NyxClock

  public init(
    store: DeviceStore, ratchet: @escaping @Sendable () -> RatchetService,
    outbox: @escaping @Sendable () -> ControlOutboxRepositoryImpl,
    clock: any NyxClock = SystemClock()
  ) {
    self.store = store
    self.ratchet = ratchet
    self.outbox = outbox
    self.clock = clock
  }

  /// Parks a new spare of `ourDid` with `peerDid`, in place of the one the pair held. Nothing is
  /// kept when no chat with the peer owes it.
  public func park(ourDid: String, peerDid: String) async throws {
    let spare = SpareBundle(try await ratchet().mintBundle(ourDid: ourDid))
    guard try await outbox().oweSpare(ourDid: ourDid, peerDid: peerDid, spare: spare) else {
      return
    }
    try await store.putSpareOut(
      SpareOutRecord(
        ourDid: ourDid, peerDid: peerDid, otk: Base64Url.encode(spare.otk),
        parkedAt: clock.currentTimeMillis))
  }

  /// Parks a first spare of `ourDid` with `peerDid`, once a session of the pair exists: the root
  /// of a chat is the only DID a spare is parked with, and one the pair already holds stays.
  public func parkIfNone(ourDid: String, peerDid: String) async throws {
    guard try await DeviceDirectory(store: store).rootOf(peerDid) == peerDid,
      try await store.spareOut(ourDid: ourDid, peerDid: peerDid) == nil
    else { return }
    try await park(ourDid: ourDid, peerDid: peerDid)
  }
}
