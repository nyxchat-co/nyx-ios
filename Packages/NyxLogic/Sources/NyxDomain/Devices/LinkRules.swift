import Foundation

/// Why the main device does not link the device that showed a code.
public enum LinkRefusal: Sendable, Hashable, CaseIterable {
  /// This device is itself a linked one: only the main device links.
  case notMain
  /// Linked devices need a subscription; a free account runs on one device.
  case noSubscription
  /// The new device runs below the account's privacy level.
  case levelBelow
  /// The account already has its main device and four linked ones.
  case limit
  /// The code belongs to a device that is already linked.
  case alreadyLinked

  /// The refusals the device that showed the code is told of; it cannot act on the other two.
  public static let told: [LinkRefusal] = [.noSubscription, .levelBelow, .limit]

  /// The name the `link-refused` frame carries.
  public var wireName: String {
    switch self {
    case .notMain: "not-main"
    case .noSubscription: "no-subscription"
    case .levelBelow: "level-below"
    case .limit: "limit"
    case .alreadyLinked: "already-linked"
    }
  }

  public init?(wireName: String) {
    guard let match = Self.allCases.first(where: { $0.wireName == wireName }) else { return nil }
    self = match
  }
}

/// What the main device checks about a link code before it asks for the PIN (navia's
/// `docs/protocol.md`, 7.6).
public enum LinkRules {
  /// An account is its main device and at most this many linked ones.
  public static let maxLinked = 4

  /// The first rule `code` breaks, or nil when the device may be linked. `linkedPeerDids` are the
  /// link DIDs of the devices already linked.
  public static func check(
    code: LinkCode, accountLevel: PrivacyLevel, isMain: Bool, subscribed: Bool,
    linkedPeerDids: [String]
  ) -> LinkRefusal? {
    if !isMain { return .notMain }
    if !subscribed { return .noSubscription }
    if code.level < accountLevel { return .levelBelow }
    if linkedPeerDids.contains(code.did) { return .alreadyLinked }
    if linkedPeerDids.count >= maxLinked { return .limit }
    return nil
  }
}
