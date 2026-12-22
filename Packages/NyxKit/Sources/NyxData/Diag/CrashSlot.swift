import Foundation
import NyxFoundation
import os

/// The one plain file the log owns: `diag/crash` under Application Support, a line of a crash
/// event per row, at most 8, the oldest dropped. A crash is learned of when the app starts, before
/// the PIN opens the database, so the line cannot wait for the table. A line holds a code, integers
/// and symbol offsets, never an identifier (`diagCrashLine`).
final class CrashSlot: Sendable {
  private static let capacity = 8

  private let url: URL
  private let lock = OSAllocatedUnfairLock()

  init(directory: URL) {
    url = directory.appending(path: "diag/crash", directoryHint: .notDirectory)
  }

  func append(_ line: String) {
    lock.withLock {
      let lines = Array((read() + [line]).suffix(Self.capacity))
      do {
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(lines.joined(separator: "\n").utf8).write(
          to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try url.excludeFromBackup()
      } catch {
        // The line is lost: a slot that cannot be written is a disk that is full or gone
      }
    }
  }

  func lines() -> [String] {
    lock.withLock { read() }
  }

  /// Removes the first `count` lines, which the table has taken: a line appended since stays.
  func drop(_ count: Int) {
    lock.withLock {
      let rest = Array(read().dropFirst(count))
      if rest.isEmpty {
        try? FileManager.default.removeItem(at: url)
      } else {
        try? Data(rest.joined(separator: "\n").utf8).write(to: url, options: .atomic)
      }
    }
  }

  func clear() {
    lock.withLock { try? FileManager.default.removeItem(at: url) }
  }

  private func read() -> [String] {
    guard let data = try? Data(contentsOf: url) else { return [] }
    return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
  }
}
