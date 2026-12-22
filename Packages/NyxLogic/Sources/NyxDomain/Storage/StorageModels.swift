/// Where Nyx's own bytes sit on this phone.
public struct StorageTotals: Sendable, Hashable {
  /// The encrypted message database, its journal files included.
  public var messagesBytes: Int64
  /// The attachment files under the app's private `attachments/` directory.
  public var mediaBytes: Int64
  /// The image and decoder caches, and the plaintext scratch of a preparation in progress.
  public var cacheBytes: Int64

  public init(messagesBytes: Int64, mediaBytes: Int64, cacheBytes: Int64) {
    self.messagesBytes = messagesBytes
    self.mediaBytes = mediaBytes
    self.cacheBytes = cacheBytes
  }

  /// The three together, wrapping as Kotlin's `Long` addition does.
  public var totalBytes: Int64 { messagesBytes &+ mediaBytes &+ cacheBytes }
}

/// What one chat takes on this phone: its message rows and the attachment files its items name.
public struct ChatStorageUsage: Sendable, Hashable {
  public var conversationId: String
  public var name: String
  public var type: ConversationType
  public var messageCount: Int
  public var mediaBytes: Int64

  public init(
    conversationId: String, name: String, type: ConversationType, messageCount: Int,
    mediaBytes: Int64
  ) {
    self.conversationId = conversationId
    self.name = name
    self.type = type
    self.messageCount = messageCount
    self.mediaBytes = mediaBytes
  }
}

/// Everything the Storage screen shows at once.
public struct StorageUsage: Sendable, Hashable {
  public var totals: StorageTotals
  public var chats: [ChatStorageUsage]

  public init(totals: StorageTotals, chats: [ChatStorageUsage]) {
    self.totals = totals
    self.chats = chats
  }
}

/// How old media has to be before "Delete media older than" removes it. The raw value is the
/// Kotlin name.
public enum MediaAge: String, Sendable, Hashable, CaseIterable {
  case days30 = "DAYS_30"
  case days90 = "DAYS_90"
  case year1 = "YEAR_1"
  case all = "ALL"

  private var days: Int64? {
    switch self {
    case .days30: 30
    case .days90: 90
    case .year1: 365
    case .all: nil
    }
  }

  /// Messages sent or received before this instant qualify. The subtraction wraps, as Kotlin's
  /// `Long` does.
  public func cutoff(now: Int64) -> Int64 {
    days.map { now &- $0 &* StorageDay.milliseconds } ?? Int64.max
  }
}

/// How long Nyx keeps messages before it deletes them from this phone on its own. The raw value is
/// the Kotlin name, which the settings file holds.
public enum AutoDeletePeriod: String, Sendable, Hashable, CaseIterable {
  case off = "OFF"
  case days30 = "DAYS_30"
  case days90 = "DAYS_90"
  case year1 = "YEAR_1"

  private var days: Int64? {
    switch self {
    case .off: nil
    case .days30: 30
    case .days90: 90
    case .year1: 365
    }
  }

  /// Whether choosing this period over `other` deletes messages the other keeps: any period is
  /// shorter than `off`, and `off` is shorter than none.
  public func isShorter(than other: AutoDeletePeriod) -> Bool {
    guard let days else { return false }
    guard let otherDays = other.days else { return true }
    return days < otherDays
  }

  /// The instant before which messages go, or nil when nothing is deleted automatically. The
  /// subtraction wraps, as Kotlin's `Long` does.
  public func cutoff(now: Int64) -> Int64? {
    days.map { now &- $0 &* StorageDay.milliseconds }
  }
}

enum StorageDay {
  /// `TimeUnit.DAYS.toMillis(1)`.
  static let milliseconds: Int64 = 24 * 60 * 60 * 1_000
}

/// Media files taken off this phone; `bytes` is what they occupied.
public struct MediaRemoval: Sendable, Hashable {
  public var items: Int
  public var bytes: Int64

  public init(items: Int, bytes: Int64) {
    self.items = items
    self.bytes = bytes
  }
}

/// What one auto-delete run removed.
public struct AutoDeleteResult: Sendable, Hashable {
  public var media: MediaRemoval
  public var messages: Int

  public init(media: MediaRemoval, messages: Int) {
    self.media = media
    self.messages = messages
  }
}

/// What "Clear this chat on this phone" removed.
public struct ClearChatResult: Sendable, Hashable {
  public var messages: Int
  public var mediaBytes: Int64

  public init(messages: Int, mediaBytes: Int64) {
    self.messages = messages
    self.mediaBytes = mediaBytes
  }
}
