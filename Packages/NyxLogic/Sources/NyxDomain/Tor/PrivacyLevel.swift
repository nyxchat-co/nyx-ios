/// How much of the person's network trail Nyx hides, chosen in Settings, Privacy. It is the one
/// stored choice: whether all chats go through Tor, whether each contact gets a mailbox of its own
/// and whether Apple's push service may wake the phone are all read from it, never kept beside it.
public enum PrivacyLevel: String, Sendable, Hashable, CaseIterable, Comparable {
  /// A direct connection, push notifications, normal calls.
  case standard
  /// All traffic over Tor; push notifications stay.
  case tor
  /// Tor, a mailbox per contact and no push: the closed app is woken through the wake log.
  case maximum

  /// All chats go through Tor ("Use Tor for all chats").
  public var torForAll: Bool { self != .standard }

  /// Each new contact gets a mailbox of its own.
  public var maxAnonymity: Bool { self == .maximum }

  /// Apple's push service may wake the phone.
  public var pushAllowed: Bool { self != .maximum }

  /// The name a backup carries the level under, the same on both platforms.
  public var backupName: String {
    switch self {
    case .standard: "standard"
    case .tor: "medium"
    case .maximum: "maximum"
    }
  }

  /// The level a backup's `name` stands for, or nil for a name that is none of the three.
  public init?(backupName name: String) {
    guard let level = Self.allCases.first(where: { $0.backupName.utf8.elementsEqual(name.utf8) })
    else { return nil }
    self = level
  }

  /// The level a `name` another device of the account sends stands for. Android names the middle
  /// one "tor" in a `settings` item, where this app says "medium": each reads both.
  public init?(deviceName name: String) {
    if name.utf8.elementsEqual("tor".utf8) {
      self = .tor
    } else {
      self.init(backupName: name)
    }
  }

  public static func < (lhs: PrivacyLevel, rhs: PrivacyLevel) -> Bool {
    func rank(_ level: PrivacyLevel) -> Int {
      switch level {
      case .standard: 0
      case .tor: 1
      case .maximum: 2
      }
    }
    return rank(lhs) < rank(rhs)
  }
}
