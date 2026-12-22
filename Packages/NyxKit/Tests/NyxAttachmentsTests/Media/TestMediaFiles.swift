import Foundation
import os

@testable import NyxAttachments

/// A `MediaFileStore` over a folder of its own, with nyx-android's `AttachmentFileStore` rules for
/// what the media tests watch: `noBackup/attachments/` and `noBackup/tmp/`, a `tmp/` emptied by the
/// first new file of the store's "process" (`emptyTmpAtStart`), holds, and the sweep of orphans
/// (`sweepOrphanedFiles()`, `armNextSweep()`, `emptyTmp()`) over the names `referenced` returns.
/// A new store over the same folder is the next process: no hold, the first sweep armed.
final class TestMediaFiles: MediaFileStore, Sendable {
  let noBackup: URL
  private let referenced: @Sendable () -> [String]
  private let state = OSAllocatedUnfairLock(
    initialState: (held: Set<String>(), swept: false, tmpEmptied: false))

  init(noBackup: URL, referenced: @escaping @Sendable () -> [String] = { [] }) {
    self.noBackup = noBackup
    self.referenced = referenced
  }

  var attachments: URL { noBackup.appending(path: "attachments", directoryHint: .isDirectory) }
  var tmp: URL { noBackup.appending(path: "tmp", directoryHint: .isDirectory) }

  /// The names under `attachments/` the sweep leaves alone though no row names them.
  var held: Set<String> { state.withLock { $0.held } }

  func newTmpFile() throws -> URL { try newTmp(".m4a") }

  func newTmpVideoFile() throws -> URL { try newTmp(".mp4") }

  func newLocalFileName() -> String { "\(UUID().uuidString.lowercased()).nyxb" }

  func fileFor(_ localFile: String) throws -> URL {
    guard !localFile.isEmpty, localFile != ".", localFile != "..", !localFile.contains("/"),
      !localFile.contains("\\")
    else { throw CocoaError(.fileNoSuchFile) }
    return attachments.appending(path: localFile, directoryHint: .notDirectory)
  }

  func hold(_ localFile: String) {
    _ = state.withLock { $0.held.insert(localFile) }
  }

  func release(_ localFile: String) {
    _ = state.withLock { $0.held.remove(localFile) }
  }

  /// Empties `tmp/`, as the app lock does.
  func emptyTmp() {
    for name in Self.names(tmp) {
      try? FileManager.default.removeItem(at: tmp.appending(path: name))
    }
  }

  /// Lets the next sweep sweep.
  func armNextSweep() {
    state.withLock { $0.swept = false }
  }

  /// Deletes every file under `attachments/` that no row names and no hold keeps, the first
  /// time after the store was made or armed; 0 at once otherwise.
  @discardableResult
  func sweepOrphanedFiles() -> Int {
    let kept: Set<String>? = state.withLock { state in
      if state.swept { return nil }
      state.swept = true
      return state.held
    }
    guard var kept else { return 0 }
    kept.formUnion(referenced())
    var deleted = 0
    for name in Self.names(attachments) where !kept.contains(Self.withoutPart(name)) {
      if (try? FileManager.default.removeItem(at: attachments.appending(path: name))) != nil {
        deleted += 1
      }
    }
    return deleted
  }

  /// The names of the files in `directory`, sorted; none when it is missing.
  static func names(_ directory: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)))
      ?? []).sorted()
  }

  private func newTmp(_ fileExtension: String) throws -> URL {
    let first = state.withLock { state in
      defer { state.tmpEmptied = true }
      return !state.tmpEmptied
    }
    if first { emptyTmp() }
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    return tmp.appending(path: "\(UUID().uuidString.lowercased())\(fileExtension)")
  }

  private static func withoutPart(_ name: String) -> String {
    name.hasSuffix(".part") ? String(name.dropLast(5)) : name
  }
}
