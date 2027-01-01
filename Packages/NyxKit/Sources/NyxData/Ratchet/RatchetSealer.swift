import Foundation
import NyxFoundation
import NyxNavia
import NyxProtocol

/// Puts a peer message into the ratchet at the one place every peer pack passes,
/// `NaviaManager.packRouted` and `packRoutedIfOpen`.
///
/// The inner message `{id, type, body}` (`dl`, the tag of the recipient root's device list, when
/// one is known, and `sent_at` on a resend or a replay, the time the
/// message was written, so the receiver stores it there) is encrypted on the pair's session, and the session blob is
/// stored before `seal(_:from:to:)` returns, so the frame Navia packs next carries a key that is
/// already spent in the database. What goes on to Navia is the outer message: a fresh random id,
/// `RatchetWire.typeMsg` and the ciphertext as its body. The inner message keeps the id the
/// receiver files the message under.
///
/// A pack that finds no session throws `RatchetNoSessionError` after asking the peer for one
/// (`RatchetService.requestReset`, rate-limited): the caller keeps the copy queued, it does not
/// fail it. A linked device asks a contact for a session only once the contact can know it
/// (`Introductions`).
public struct RatchetSealer: RatchetPacking {
  private let service: @Sendable () -> RatchetService
  private let devices: @Sendable () -> DeviceDirectory
  private let firstWriteHeld: @Sendable (_ ourDid: String) async -> Bool
  private let introductions: (@Sendable () -> Introductions)?
  private let clock: any NyxClock
  private let newID: @Sendable () -> String

  /// - Parameters:
  ///   - firstWriteHeld: whether nothing is to be written from our DID yet (`FirstWriteWait`); what
  ///     would leave stays queued.
  ///   - introductions: nil where this device is never a linked one, as in a test.
  public init(
    service: @escaping @Sendable () -> RatchetService,
    devices: @escaping @Sendable () -> DeviceDirectory,
    firstWriteHeld: @escaping @Sendable (String) async -> Bool,
    introductions: (@Sendable () -> Introductions)?,
    clock: any NyxClock = SystemClock(),
    newID: @escaping @Sendable () -> String = WireLimits.newID
  ) {
    self.service = service
    self.devices = devices
    self.firstWriteHeld = firstWriteHeld
    self.introductions = introductions
    self.clock = clock
    self.newID = newID
  }

  public func senderDid(forRoot did: String) async throws -> String {
    try await devices().ourDeviceDid(did)
  }

  public func seal(_ message: RatchetOutbound, from: String, to: String) async throws
    -> RatchetOutbound
  {
    if RatchetWire.bareSendTypes.contains(message.type) { return message }
    // Neither a spare is spent nor an `init` asked for
    if await firstWriteHeld(from) { throw RatchetNoSessionError() }
    let ratchet = service()
    let plaintext = RatchetWire.innerBytes(
      id: message.id, type: message.type, body: message.body,
      createdTime: clock.currentTimeMillis, sentAt: message.sentAt,
      dl: try await devices().listTag(forPeer: to),
      // The admin of a group learns which members can take it over from this mark, which nobody
      // else is sent
      adm: try await ratchet.recordsAsAdmin(ourDid: from, peerDid: to))
    let ct: Data
    do {
      ct = try await ratchet.encryptUnlessHeld(ourDid: from, peerDid: to, plaintext: plaintext)
    } catch let error as RatchetNoSessionError {
      // A held pair has its session: no spare is spent and no `init` asked for
      if ratchet.isHeld(ourDid: from, peerDid: to) { throw error }
      // A device that parked a spare is reached from it, so no `init` has to leave for it
      guard try await startFromSpare(ratchet, from: from, to: to) else {
        if try await mayAskForSession(from: from, to: to) { await askSession(from: from, to: to) }
        throw error
      }
      ct = try await ratchet.encryptUnlessHeld(ourDid: from, peerDid: to, plaintext: plaintext)
    }
    return RatchetOutbound(
      id: newID(), type: RatchetWire.typeMsg,
      body: RatchetWire.outerBody(ct, devices: try await inBandList(ct, from: from)))
  }

  /// The signed list of our root that rides beside the first pre-key message of a linked device,
  /// so the receiver can file the device under its root before it opens anything; nil on the main
  /// device and on any message that is not a pre-key.
  private func inBandList(_ ct: Data, from: String) async throws -> Data? {
    let devices = devices()
    let ourRoot = try await devices.rootOf(from)
    guard ourRoot != from, service().isPreKey(ct) else { return nil }
    return try await devices.ownList(ourRoot)
  }

  /// Starts the session from `from` to `to` on the spare bundle `to` parked with us, spending it;
  /// false when there is none, or no identity key of `to` is pinned.
  private func startFromSpare(_ ratchet: RatchetService, from: String, to: String) async throws
    -> Bool
  {
    guard let ik = try await ratchet.pinnedKey(ourDid: from, peerDid: to),
      let spare = try await devices().takeSpare(ourDid: from, peerDid: to),
      let otk = Base64Url.decode(spare.otk), let kem = Base64Url.decode(spare.kem)
    else { return false }
    let bundle = PeerBundle(ik: ik, otk: otk, kem: kem, caps: UInt8(truncatingIfNeeded: spare.caps))
    return try await ratchet.startOutbound(ourDid: from, peerDid: to, bundle: bundle)
  }

  /// Asks `to` for a session: at once where it can know `from`, else once the main device has
  /// announced their chat.
  private func askSession(from: String, to: String) async {
    guard let introductions else {
      return await service().requestReset(ourDid: from, peerDid: to, reason: .new)
    }
    await introductions().whenKnown(ourDid: from, peerDid: to) { [service] in
      let ratchet = service()
      if try await !ratchet.hasSession(ourDid: from, peerDid: to) {
        await ratchet.requestReset(ourDid: from, peerDid: to, reason: .new)
      }
    }
  }

  /// Whether a pack that found no session may ask the peer for one. A frame that is no message of
  /// the user (`NoDeviceInit`) asks no device of a linked account, only a root.
  private func mayAskForSession(from: String, to: String) async throws -> Bool {
    guard NoDeviceInit.active else { return true }
    return try await devices().rootOf(to) == to
  }

  public func awaits(from: String, to: String) async throws -> Bool {
    let ratchet = service()
    let ours = try await devices().ourDeviceDid(from)
    if await firstWriteHeld(ours) { return true }
    if ratchet.isHeld(ourDid: ours, peerDid: to) { return true }
    return try await !ratchet.hasSession(ourDid: ours, peerDid: to)
  }

  public func forget(did: String) async throws {
    try await service().forgetDid(did)
  }

  public func mintBundle(did: String) async throws -> PeerBundle {
    try await service().mintBundle(ourDid: did)
  }

  public func startOutbound(ourDid: String, peerDid: String, bundle: PeerBundle) async throws {
    try await service().startOutbound(ourDid: ourDid, peerDid: peerDid, bundle: bundle)
  }

  public func rebindPeer(
    ourDid: String, oldPeerDid: String, newPeerDid: String, bundle: PeerBundle,
    alongside: @Sendable () async throws -> Void
  ) async throws {
    try await service().rebindPeer(
      ourDid: ourDid, oldPeerDid: oldPeerDid, newPeerDid: newPeerDid, bundle: bundle,
      alongside: alongside)
  }

  public func peersAdded(ourGroupDid: String, memberDids: [String]) async throws {
    let ratchet = service()
    let known = introductions?()
    let speaking = try await devices().ourDeviceDid(ourGroupDid)
    for member in memberDids {
      // A string comparison by code units, as Kotlin's `String.compareTo`
      if Self.isLess(ourGroupDid, member),
        try await ratchet.needsSession(ourDid: ourGroupDid, peerDid: member)
      {
        // A linked device a new member cannot know yet leaves the asking to the main device
        if let known, try await !known.isKnown(ourDid: speaking, peerDid: member) { continue }
        await ratchet.requestReset(ourDid: ourGroupDid, peerDid: member, reason: .new)
      }
    }
    try await ratchet.recheckHeldInits(ourGroupDid)
  }

  public func peersRemoved(ourGroupDid: String, memberDids: [String]) async throws {
    let ratchet = service()
    for member in memberDids { try await ratchet.forgetPeer(ourDid: ourGroupDid, peerDid: member) }
  }

  /// Kotlin's `a < b` on strings: by UTF-16 code unit, which Swift's `String <` does not do (it
  /// compares by Unicode canonical order).
  static func isLess(_ a: String, _ b: String) -> Bool {
    a.utf16.lexicographicallyPrecedes(b.utf16)
  }
}
