import os

@testable import NyxFoundation

/// A `LogSink` that keeps every line written to it, in order.
final class RecordingSink: LogSink {
  struct Entry: Equatable, Sendable {
    let level: NyxLog.Level
    let category: String
    let message: String
  }

  private let recorded = OSAllocatedUnfairLock(initialState: [Entry]())

  /// The lines written so far, oldest first.
  var entries: [Entry] { recorded.withLock { $0 } }

  func write(_ level: NyxLog.Level, category: String, message: String) {
    recorded.withLock { $0.append(Entry(level: level, category: category, message: message)) }
  }
}
