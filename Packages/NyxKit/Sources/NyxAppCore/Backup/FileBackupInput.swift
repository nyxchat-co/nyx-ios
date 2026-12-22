import Foundation
import NyxBackup
import NyxDomain
import NyxFoundation

/// `BackupInput` over the file the user picked: the security-scoped URL the document picker gave,
/// opened for reading with the archive's magic checked (`FileArchiveSource`).
///
/// A file that does not start with the magic is `BackupInputOpening.notAnArchive`, a file that
/// cannot be opened is `.unavailable`. The source keeps the URL's security scope open until it is
/// closed, so a restore reads the file for as long as it runs.
struct FileBackupInput: BackupInput {
  let url: URL
  var log = NyxLog(.backup)

  func open() -> BackupInputOpening {
    do {
      return .opened(try FileArchiveSource(url: url))
    } catch FileArchiveError.notAnArchive {
      return .notAnArchive
    } catch {
      log.warning("The backup file was not opened: \(errorTypeName(error))")
      return .unavailable
    }
  }
}
