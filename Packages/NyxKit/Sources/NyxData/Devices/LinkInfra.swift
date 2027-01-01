import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol

/// The facts the main device checks of its own account when a link code is read.
public struct AccountLinkEnvironment: LinkEnvironment {
  private let currentLevel: @Sendable () -> PrivacyLevel
  private let isSubscribed: @Sendable () async -> Bool
  private let name: @Sendable () -> String

  public init(
    level: @escaping @Sendable () -> PrivacyLevel,
    subscribed: @escaping @Sendable () async -> Bool,
    deviceName: @escaping @Sendable () -> String
  ) {
    currentLevel = level
    isSubscribed = subscribed
    name = deviceName
  }

  public func level() async -> PrivacyLevel { currentLevel() }

  public func subscribed() async -> Bool { await isSubscribed() }

  public func deviceName() -> String { name() }

  public func platform() -> String { "ios" }
}

/// `DeviceLinkTransport` over Navia, the mediator and the ratchet: the plumbing a link pair shares with an
/// invite. nyx-android's `NaviaLinkTransport`.
///
/// A link DID is advertised only once the row of its pair is stored, as the advertise writer reads
/// the rows to tell a link DID from a chat DID, so `mintLinkDid()` only makes the DID and
/// `advertiseLink(_:)` follows.
public struct NaviaLinkTransport: DeviceLinkTransport {
  private let navia: any NaviaRepository
  private let origin: MediatorOriginConfig
  private let mediatorDID: String
  private let advertiser: any MediatorAdvertising
  private let keyDirectory: any InviteKeyDirectory
  private let wire: any ControlWire
  private let account: AccountStore
  private let socket: any WebSocketRepository
  private let ratchet: @Sendable () -> RatchetService
  private let receiveDids: any ReceiveDidFactory
  private let anonymity: any MaximumAnonymityRepository
  private let mailboxes: MailboxStore
  private let closer: any MailboxClosing
  private let log = NyxLog(.chat)

  public init(
    navia: any NaviaRepository, origin: MediatorOriginConfig, mediatorDID: String,
    advertiser: any MediatorAdvertising, keyDirectory: any InviteKeyDirectory,
    wire: any ControlWire, account: AccountStore, socket: any WebSocketRepository,
    ratchet: @escaping @Sendable () -> RatchetService, receiveDids: any ReceiveDidFactory,
    anonymity: any MaximumAnonymityRepository, mailboxes: MailboxStore,
    closer: any MailboxClosing
  ) {
    self.receiveDids = receiveDids
    self.anonymity = anonymity
    self.mailboxes = mailboxes
    self.closer = closer
    self.navia = navia
    self.origin = origin
    self.mediatorDID = mediatorDID
    self.advertiser = advertiser
    self.keyDirectory = keyDirectory
    self.wire = wire
    self.account = account
    self.socket = socket
    self.ratchet = ratchet
  }

  public func mintLinkDid() async -> String? {
    // The account exists, and the mediator is reachable, before anything is linked to it: a new
    // device has no other reason to be online yet
    guard await ensureAccount() else { return nil }
    if anonymity.isOn { return await mintMailbox(conversation: nil) }
    return await generate()
  }

  public func advertiseLink(_ did: String) async -> Bool {
    // A mailbox is connected and registered when it is minted, and never advertised
    if (try? await mailboxes.get(did: did)) != nil { return true }
    guard case .success? = try? await advertiser.advertise(did, request: .changed) else {
      advertiser.advertiseLater(did)
      log.debug("A link DID was not advertised")
      return false
    }
    return true
  }

  public func mintLinkBundle(ourDid: String) async -> PeerBundle? {
    guard let bundle = await mintBundle(ourDid: ourDid),
      case .ok? = try? await keyDirectory.publish(did: ourDid, kem: bundle.kem)
    else { return nil }
    return bundle
  }

  public func mintDeviceDid(conversation: String) async -> String? {
    if anonymity.isOn { return await mintMailbox(conversation: conversation) }
    guard let did = await generate() else { return nil }
    guard case .success? = try? await advertiser.advertise(did, request: .opening(.chat)) else {
      advertiser.advertiseLater(did)
      return nil
    }
    return did
  }

  public func deviceDidsKept(_ dids: [String]) {
    advertiser.advertiseLater(inTurn: dids)
  }

  public func discardDeviceDid(_ did: String) async {
    await closer.closeMailbox(ourDid: did, peerDids: [])
  }

  public func mintBundle(ourDid: String) async -> PeerBundle? {
    guard case .success(let bundle) = await navia.mintRatchetBundle(did: ourDid) else {
      return nil
    }
    return bundle
  }

  public func startSession(ourDid: String, peerDid: String, keys: InviteKeys) async -> Bool {
    guard case .ok(let kem)? = try? await keyDirectory.fetch(did: peerDid, as: ourDid),
      let bundle = keys.bundle(with: kem)
    else { return false }
    guard
      case .success = await navia.startRatchetSession(
        ourDid: ourDid, peerDid: peerDid, bundle: bundle)
    else { return false }
    return true
  }

  public func send(envelope: String, ourDid: String, peerDid: String) async -> WireResult {
    (try? await wire.send(envelope: envelope, from: ourDid, to: peerDid)) ?? .unconfirmed
  }

  public func retire(ourDid: String, peerDid: String) async {
    if !peerDid.isEmpty {
      do {
        try await ratchet().forgetPeer(ourDid: ourDid, peerDid: peerDid)
      } catch {
        log.warning("A link pair's session was not dropped: \(errorTypeName(error))")
      }
    }
    // A mailbox is closed on the mediator later; it is never advertised, so no closing advertise
    if await closer.isOpenMailbox(ourDid) {
      await closer.closeMailbox(ourDid: ourDid, peerDids: [])
    } else {
      advertiser.advertiseLater(ourDid)
    }
  }

  /// A mailbox, which is connected, registered with the wake log and funded by the factory, and is
  /// never advertised. It carries `conversation` when it is a device's DID in a chat.
  private func mintMailbox(conversation: String?) async -> String? {
    guard let endpoint = origin.origin,
      case .success(let did) = await receiveDids.mint(
        serviceEndpoint: endpoint, routingKeys: [mediatorDID])
    else {
      log.debug("A mailbox for a device could not be prepared")
      return nil
    }
    if let conversation { _ = try? await mailboxes.bind(did: did, conversation: conversation) }
    return did
  }

  private func generate() async -> String? {
    guard let endpoint = origin.origin,
      case .success(let did) = await navia.generateDID(
        serviceEndpoint: endpoint, routingKeys: [mediatorDID])
    else { return nil }
    return did
  }

  /// The mediator DID of the account, made when none is, and the socket it dials with.
  private func ensureAccount() async -> Bool {
    if !(await navia.isInitialized()) {
      do { try await navia.initialize() } catch { return false }
    }
    if (try? await account.get())?.mediatorDid == nil {
      guard
        case .success(let did) = await navia.generateDID(
          serviceEndpoint: MediatorPlaintext.typeAuth, routingKeys: []),
        (try? await account.setMediatorDid(did)) != nil
      else { return false }
    }
    if !socket.isConnected {
      try? await socket.connect()
      _ = try? await socket.awaitConnected(timeoutMs: 20_000)
    }
    return socket.isConnected
  }
}

/// `Closer` over Navia, which holds the key of each DID of ours.
public struct NaviaCloser: Closer {
  private let navia: NaviaManager
  private let log = NyxLog(.chat)

  public init(navia: NaviaManager) {
    self.navia = navia
  }

  public func sign(_ did: String) async throws -> Data? {
    try await unlessClosed { try await navia.signDidClosingIfOpen(did: did) }
  }

  public func owner(of closing: Data) async throws -> String? {
    try await unlessClosed { try await navia.verifyDidClosingIfOpen(blob: closing) }
  }

  private func unlessClosed<T: Sendable>(_ call: () async throws -> T) async throws -> T? {
    do {
      return try await call()
    } catch let closed as NaviaClosedError {
      throw closed
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // The type only: a Navia error can quote a DID
      log.debug("A closing was not signed or not read: \(errorTypeName(error))")
      return nil
    }
  }
}

/// `ListSigner` over Navia: the root's key is in its store on the main device.
public struct NaviaListSigner: ListSigner {
  private let navia: NaviaManager

  public init(navia: NaviaManager) {
    self.navia = navia
  }

  public func sign(root: String, version: UInt32, devices: [(did: String, ik: Data)]) async throws
    -> SignedList
  {
    let blob = try await navia.signDeviceListIfOpen(
      rootDid: root, version: version, devices: devices.map { ListedDevice(did: $0.did, ik: $0.ik) }
    )
    return SignedList(blob: blob, tag: try navia.deviceListTag(blob))
  }

  public func tag(of blob: Data) async throws -> String {
    try navia.deviceListTag(blob)
  }
}
