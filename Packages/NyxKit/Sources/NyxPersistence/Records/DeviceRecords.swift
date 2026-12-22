import Foundation
import GRDB

/// The signed device list of one root, a row of `device_lists` (navia's `docs/protocol.md`, 7.6).
/// `own` marks the list of a root of our own account. `tag` is the `dl` of a message that used the
/// list, `blob` the signed list as received.
///
/// Its description names the version only.
public struct DeviceListRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord,
  CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "device_lists"

  public var rootDid: String
  public var own: Bool
  public var version: Int64
  public var tag: String
  public var blob: Data

  public init(rootDid: String, own: Bool, version: Int64, tag: String, blob: Data) {
    self.rootDid = rootDid
    self.own = own
    self.version = version
    self.tag = tag
    self.blob = blob
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case rootDid = "root_did"
    case own
    case version
    case tag
    case blob
  }

  public var description: String { "DeviceListRecord(version=\(version))" }

  public var debugDescription: String { description }
}

/// One linked device a list names, a row of `devices`. `thisDevice` marks the DID this device
/// itself uses under one of our roots; `retiredAt` is when the root signed a list without it.
public struct DeviceRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
  public static let databaseTableName = "devices"

  public var rootDid: String
  public var deviceDid: String
  public var ik: Data
  public var thisDevice: Bool
  public var retiredAt: Int64?
  /// On the main device, the linked device of this account that minted this DID under one of our
  /// roots; nil for a peer's device.
  public var ownerDeviceId: String?
  /// A DID that a `devices` row named and the device itself has not yet vouched for in band; the
  /// list that device sends replaces such a claim.
  public var provisional: Bool

  public init(
    rootDid: String, deviceDid: String, ik: Data, thisDevice: Bool = false,
    retiredAt: Int64? = nil, ownerDeviceId: String? = nil, provisional: Bool = false
  ) {
    self.provisional = provisional
    self.rootDid = rootDid
    self.deviceDid = deviceDid
    self.ik = ik
    self.thisDevice = thisDevice
    self.retiredAt = retiredAt
    self.ownerDeviceId = ownerDeviceId
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case rootDid = "root_did"
    case deviceDid = "device_did"
    case ik
    case thisDevice = "this_device"
    case retiredAt = "retired_at"
    case ownerDeviceId = "owner_device_id"
    case provisional
  }
}

/// The spare bundle a peer DID parked with one of our DIDs, a row of `spares_in`: what a session
/// to that DID starts from when nothing else is known of it. `otk` and `kem` are base64url.
///
/// Its description names nothing of the keys.
public struct SpareInRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord,
  CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "spares_in"

  public var peerDid: String
  public var ourDid: String
  public var otk: String
  public var kem: String
  public var caps: Int64
  public var receivedAt: Int64

  public init(
    peerDid: String, ourDid: String, otk: String, kem: String, caps: Int64, receivedAt: Int64
  ) {
    self.peerDid = peerDid
    self.ourDid = ourDid
    self.otk = otk
    self.kem = kem
    self.caps = caps
    self.receivedAt = receivedAt
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case peerDid = "peer_did"
    case ourDid = "our_did"
    case otk
    case kem
    case caps
    case receivedAt = "received_at"
  }

  public var description: String { "SpareInRecord" }

  public var debugDescription: String { description }
}

/// The spare bundle one of our DIDs parked with a peer, a row of `spares_out`: `otk` names the
/// bundle, `consumedAt` is when a pre-key message of the peer used it up.
public struct SpareOutRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
  public static let databaseTableName = "spares_out"

  public var ourDid: String
  public var peerDid: String
  public var otk: String
  public var parkedAt: Int64
  public var consumedAt: Int64?

  public init(
    ourDid: String, peerDid: String, otk: String, parkedAt: Int64, consumedAt: Int64? = nil
  ) {
    self.ourDid = ourDid
    self.peerDid = peerDid
    self.otk = otk
    self.parkedAt = parkedAt
    self.consumedAt = consumedAt
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case ourDid = "our_did"
    case peerDid = "peer_did"
    case otk
    case parkedAt = "parked_at"
    case consumedAt = "consumed_at"
  }
}

/// Another device of our own account, a row of `own_devices`, with the link pair that reaches it:
/// our link DID and its.
public struct OwnDeviceRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
  public static let databaseTableName = "own_devices"

  public var id: String
  public var name: String
  public var platform: String
  public var main: Bool
  public var linkOurDid: String
  public var linkPeerDid: String

  public init(
    id: String, name: String, platform: String, main: Bool, linkOurDid: String,
    linkPeerDid: String
  ) {
    self.id = id
    self.name = name
    self.platform = platform
    self.main = main
    self.linkOurDid = linkOurDid
    self.linkPeerDid = linkPeerDid
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case id
    case name
    case platform
    case main
    case linkOurDid = "link_our_did"
    case linkPeerDid = "link_peer_did"
  }
}
