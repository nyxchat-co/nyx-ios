import Foundation
import NyxAttachments
import NyxBackup
import NyxDomain
import NyxFoundation
import os

/// `BackupOutput` as a document of the app's export directory that is handed to the document
/// picker once the archive is written: the iOS side of nyx-android's `BackupOutput`, whose
/// document picker chooses the file before the archive is written.
///
/// `open()` makes the document, `ExportDirectory.newDocument(named:)`, under the name the screen
/// offers, and writes to it through `FileArchiveSink`. `deliver()` shows it in the picker, which
/// saves a copy where the user chooses. `discard()` deletes the document, and `deliver()` deletes
/// it when it is done, so the ciphertext stays in the app's directory for as long as the backup
/// runs and the picker is open.
final class ExportedBackupOutput: BackupOutput {
  private let directory: ExportDirectory
  private let fileName: String
  private let present: @MainActor @Sendable (URL) async -> Bool
  private let document = OSAllocatedUnfairLock<URL?>(initialState: nil)
  private let log: NyxLog

  init(
    directory: ExportDirectory, fileName: String,
    present: @escaping @MainActor @Sendable (URL) async -> Bool,
    log: NyxLog = NyxLog(.backup)
  ) {
    self.directory = directory
    self.fileName = fileName
    self.present = present
    self.log = log
  }

  func open() -> (any ArchiveByteSink)? {
    do {
      let file = try directory.newDocument(named: fileName)
      document.withLock { $0 = file }
      return try FileArchiveSink(url: file)
    } catch {
      log.warning("The backup file was not opened: \(errorTypeName(error))")
      discard()
      return nil
    }
  }

  func deliver() async -> Bool {
    guard let file = document.withLock({ $0 }) else { return false }
    let delivered = await present(file)
    discard()
    return delivered
  }

  func discard() {
    guard
      let file = document.withLock({ document -> URL? in
        defer { document = nil }
        return document
      })
    else { return }
    directory.delete(file)
  }
}
