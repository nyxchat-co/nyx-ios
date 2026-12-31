import Foundation
import NyxAttachments
import NyxNavia

/// What the archive needs of Navia's store: the three calls of nyx-android's `NaviaManager` that
/// `BackupExporter` and `BackupImporter` make. `NaviaManager` is the app's; a test hands in a
/// store held in memory.
protocol NaviaEntryStore: Sendable {
  /// Every entry of `category`, as the store holds it.
  func exportEntries(category: String) async throws -> [NaviaRawEntry]

  /// Writes `entries` into `category` as they are; fails on a key that already exists.
  func importEntries(category: String, entries: [NaviaRawEntry]) async throws

  /// Removes the entry under `key`; throws a `not found` error for one the store does not hold.
  func remove(category: String, key: String) async throws
}

extension NaviaManager: NaviaEntryStore {}

/// Where an attachment file named `localFile` lives: the one call the archive makes of
/// `AttachmentFileStore`.
protocol BackupFileStore: Sendable {
  /// The file `localFile` names under the attachments directory.
  ///
  /// - Throws: `LocalFileNameError` for a name that is not a single path segment; what the file
  ///   system throws.
  func fileFor(_ localFile: String) throws -> URL

  /// Keeps the sweep of the files no row names away from `localFile` until `release(_:)`.
  func hold(_ localFile: String)

  func release(_ localFile: String)
}

extension AttachmentFileStore: BackupFileStore {}

/// Whether `error` says a Navia entry was not there: Android's `message.contains("not found",
/// ignoreCase = true)`, the way Askar words a missing entry. Navia's error says so in its own
/// message, which this reads without handing it on.
func isMissingNaviaEntry(_ error: any Error) -> Bool {
  NaviaManager.isMissingEntry(error)
}
