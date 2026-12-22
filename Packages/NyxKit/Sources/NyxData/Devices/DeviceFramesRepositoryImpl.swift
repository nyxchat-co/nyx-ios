import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// Applies the `devices` and `spare` frames of a peer (navia's `docs/protocol.md`, 7.6).
///
/// The handler document names the peer's root as `from`, our root as `to` and the device DID the
/// frame came from as `via`, so a frame of an unknown or retired DID never gets here. A `devices`
/// frame goes through `DeviceListIntake`; when it adds a device and carries that device's spare
/// bundle, the session to it starts at once from the bundle and the identity key the list pins, so
/// nothing is sent to announce it. A `spare` frame is kept for the device that sent it.
public final class DeviceFramesRepositoryImpl: DeviceFramesRepository {
  private let intake: DeviceListIntake
  private let store: DeviceStore
  private let peers: any RatchetPeerDirectory
  private let ratchet: @Sendable () -> RatchetService
  private let clock: any NyxClock
  private let log = NyxLog(.chat)

  public init(
    intake: DeviceListIntake, store: DeviceStore, peers: any RatchetPeerDirectory,
    ratchet: @escaping @Sendable () -> RatchetService, clock: any NyxClock = SystemClock()
  ) {
    self.intake = intake
    self.store = store
    self.peers = peers
    self.ratchet = ratchet
    self.clock = clock
  }

  public func applyDevices(messageJson: String) async throws {
    guard let frame = Frame(messageJson), let body = DevicesBody.decode(frame.body) else {
      log.debug("Unreadable devices frame dropped")
      return
    }
    // Only a root speaks for its list: a row that came through a device of it is not the root's
    guard frame.via == nil else {
      log.debug("A devices frame that came through a device dropped")
      return
    }
    let ourDid = try await DeviceDirectory(store: store).ourDeviceDid(frame.to)
    guard
      case .applied = try await intake.apply(body.list, ourDid: ourDid, expectedRoot: frame.from)
    else {
      log.debug("A devices frame changed nothing")
      return
    }
    for owned in body.bundles {
      guard let device = try await store.device(owned.owner), device.retiredAt == nil,
        device.rootDid == frame.from,
        try await !ratchet().hasSession(ourDid: ourDid, peerDid: owned.owner)
      else { continue }
      try await ratchet().startOutbound(
        ourDid: ourDid, peerDid: owned.owner, bundle: owned.spare.bundle(ik: device.ik))
    }
  }

  public func applySpare(messageJson: String) async throws {
    guard let frame = Frame(messageJson), let spare = SpareBundle.decode(body: frame.body) else {
      log.debug("Unreadable spare frame dropped")
      return
    }
    guard try await peers.isKnownPeer(ourDid: frame.to, peerDid: frame.from) else {
      log.debug("A spare frame from a DID that is no peer dropped")
      return
    }
    let ourDid = try await DeviceDirectory(store: store).ourDeviceDid(frame.to)
    try await store.putSpareIn(
      SpareInRecord(
        peerDid: frame.via ?? frame.from, ourDid: ourDid, otk: Base64Url.encode(spare.otk),
        kem: Base64Url.encode(spare.kem), caps: Int64(spare.caps),
        receivedAt: clock.currentTimeMillis))
  }

  /// The parts of a handler document these frames read.
  private struct Frame {
    let from: String
    let to: String
    let via: String?
    let body: JSONValue?

    init?(_ messageJson: String) {
      guard let json = try? JSONObject(parsing: messageJson),
        let from = json.optNonEmptyString("from"),
        let to = json.optJSONArray("to")?.optNonEmptyString(0)
      else { return nil }
      self.from = from
      self.to = to
      via = json.optNonEmptyString("via")
      body = json.opt("body")
    }
  }
}
