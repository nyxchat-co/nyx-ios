import Foundation
import NyxFoundation
import NyxTor

/// A wake key as the open app hands it to the store: the key (32 bytes, unpadded base64url) and
/// until when its mailbox is muted, in epoch milliseconds.
public struct WakeKey: Sendable, Equatable {
  public let key: String
  public let muteUntilMs: Int64

  public init(key: String, muteUntilMs: Int64 = 0) {
    self.key = key
    self.muteUntilMs = muteUntilMs
  }
}

/// One mailbox as the closed app knows it: the `id` of its wake key and until when it is muted, in
/// epoch milliseconds. It holds no key, no kind, no DID and no conversation id: the app that has the
/// database maps an id back to its mailbox.
public struct WakeSlot: Sendable, Equatable, Codable {
  public let id: String
  public var muteUntilMs: Int64

  public init(id: String, muteUntilMs: Int64 = 0) {
    self.id = id
    self.muteUntilMs = muteUntilMs
  }

  /// The id of the wake `key`, or nil when it is not 32 bytes of unpadded base64url.
  public static func id(of key: String) -> String? {
    guard let bytes = Base64Url.decode(key), bytes.count == WakeTags.keyBytes else { return nil }
    return WakeTags.slotId(of: bytes)
  }

  /// The key among `keys` whose slot id is `slot`.
  public static func key(of slot: String, among keys: [Data]) -> Data? {
    keys.first { $0.count == WakeTags.keyBytes && WakeTags.slotId(of: $0) == slot }
  }
}

/// The first log position not read yet: entry `index` of `day`.
public struct WakeCursor: Sendable, Equatable, Codable {
  public let day: UInt32
  public let index: UInt64

  public init(day: UInt32, index: UInt64) {
    self.day = day
    self.index = index
  }
}

/// The bridge choice of Advanced > Tor as the closed app reads it: a copy of the entry in the
/// encrypted preferences, in the file the wake keys are in, because the preferences are readable
/// only while the phone is unlocked. `lines` are the webtunnel bridge lines, empty when there are
/// none.
public struct WakeBridges: Sendable, Equatable, Codable {
  public let lines: [String]

  public init(_ choice: TorBridgeChoice) {
    lines = choice.webtunnel?.lines ?? []
  }

  /// The choice this copy stands for, or nil when its lines no longer parse.
  var choice: TorBridgeChoice? {
    if lines.isEmpty { return TorBridgeChoice() }
    guard let bridges = try? TorBridgeSetting.Webtunnel.parse(lines.joined(separator: "\n"))
    else { return nil }
    return TorBridgeChoice(webtunnel: bridges)
  }
}

/// What a closed app may read before the PIN: the slots, the tags they give for the days from the
/// cursor to a week ahead (`days`, each `slots.count × 48 × 8` bytes in slot order), the log
/// cursor, the slots that hit and are not yet dialled, and the bridge choice Tor starts with. No key
/// and no kind. `description` holds counts only.
public struct WakeState: Sendable, Equatable, Codable, CustomStringConvertible {
  public var slots: [WakeSlot] = []
  public var days: [UInt32: Data] = [:]
  public var cursor: WakeCursor?
  public var pending: Set<String> = []
  public var bridges: WakeBridges?
  /// Which route worked last, so a pass that cannot learn one starts on it.
  public var bridgeMemory: TorBridgeMemory?
  /// When the daily main connection is due, epoch milliseconds; nil before the first was drawn.
  /// Drawn whether or not anything waits for it.
  public var mainDialAt: Int64?

  public init(
    slots: [WakeSlot] = [], days: [UInt32: Data] = [:], cursor: WakeCursor? = nil,
    pending: Set<String> = [], bridges: WakeBridges? = nil, bridgeMemory: TorBridgeMemory? = nil
  ) {
    self.slots = slots
    self.days = days
    self.cursor = cursor
    self.pending = pending
    self.bridges = bridges
    self.bridgeMemory = bridgeMemory
  }

  public var description: String {
    "WakeState(slots: \(slots.count), days: \(days.count), pending: \(pending.count))"
  }
}

/// Which day of the wake log is today. The log of a new day rolls over a minute after midnight,
/// when its first page can be there.
enum WakeClock {
  static let dayRollGrace: Int64 = 60_000
  static let dayMs: Int64 = 86_400_000

  /// The index a read asks from: the cursor's block of 4096 entries, so the exact cursor, which
  /// is one phone's pseudonym, never reaches the mediator.
  static func coarse(_ index: UInt64) -> UInt64 { index & ~0xFFF }

  static func today(now: Int64) -> Int { Int(max(0, (now - dayRollGrace) / dayMs)) }
}
