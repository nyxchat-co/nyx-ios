import Foundation
import NyxFoundation

/// One piece of the wake log: the entries of `day` from `firstIndex` on, each an 8-byte tag read as
/// a `UInt64`. The wire form is `u32be day, u32be first_index, u32be count, u32be 0`, then `count`
/// tags, the same for `GET /wake/v1/log` and for the frames of the stream.
public struct WakeLogPage: Sendable, Equatable {
  public let day: UInt32
  public let firstIndex: UInt64
  public let entries: [UInt64]

  public init(day: UInt32, firstIndex: UInt64, entries: [UInt64]) {
    self.day = day
    self.firstIndex = firstIndex
    self.entries = entries
  }

  public var endIndex: UInt64 { firstIndex + UInt64(entries.count) }

  /// The page `bytes` hold, or nil when they are not one: a short header, a reserved word that is
  /// not zero, or a count that does not fit.
  public init?(bytes: Data) {
    let header = AppConstants.Mailbox.logHeaderBytes
    guard bytes.count >= header else { return nil }
    let bytes = Data(bytes)
    func word(_ index: Int) -> UInt32 {
      bytes[index * 4..<index * 4 + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }
    let count = Int(word(2))
    guard word(3) == 0, count <= AppConstants.Mailbox.logMaxEntries,
      bytes.count == header + count * AppConstants.Mailbox.tagBytes
    else { return nil }
    day = word(0)
    firstIndex = UInt64(word(1))
    entries = (0..<count).map { entry in
      let start = header + entry * AppConstants.Mailbox.tagBytes
      return bytes[start..<start + AppConstants.Mailbox.tagBytes].reduce(0) { $0 << 8 | UInt64($1) }
    }
  }
}
