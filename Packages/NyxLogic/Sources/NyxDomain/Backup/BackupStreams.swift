/// What opening the backup file the user picked gave.
public enum BackupInputOpening: Sendable {
  /// The file's bytes, to read once: a restore closes the source.
  case opened(any ArchiveByteSource)

  /// The file does not start with the archive's magic. Android reads the same file as a damaged
  /// archive, which is `BackupFailure.corrupt`.
  case notAnArchive

  /// The file can no longer be opened (`null` on Android).
  case unavailable
}

/// Opens the backup file the user picked for reading. Called once per attempt: a restore closes
/// the source it gets.
public protocol BackupInput: Sendable {
  func open() -> BackupInputOpening
}

/// Where a backup file goes.
///
/// Android's document picker chooses the file before the archive is written and the archive is
/// written into it. The iOS picker exports a file that exists, so the archive is written to a file
/// of the app's own, and `deliver()` then hands it to the user.
public protocol BackupOutput: Sendable {
  /// Opens the file to write; nil when it cannot be opened.
  func open() -> (any ArchiveByteSink)?

  /// Hands the finished file to the user, who chooses where it goes. True when it went somewhere,
  /// false when the user cancelled or it could not be shown.
  func deliver() async -> Bool

  /// Deletes the file: a backup that was cancelled, failed or not delivered leaves no document
  /// behind.
  func discard()
}

/// `nyx-backup-YYYY-MM-DD.nyxa`, with the date written as `LocalDate.toString()` writes it: the
/// year in at least four digits, a `+` before one of five or more and a `-` before a negative one.
public func backupFileName(year: Int, month: Int, day: Int) -> String {
  "nyx-backup-\(isoYear(year))-\(twoDigits(month))-\(twoDigits(day)).nyxa"
}

private func twoDigits(_ value: Int) -> String {
  value < 10 ? "0\(value)" : "\(value)"
}

private func isoYear(_ year: Int) -> String {
  let magnitude = abs(year)
  let digits = String(magnitude)
  let padded = String(repeating: "0", count: max(0, 4 - digits.count)) + digits
  if year < 0 { return "-" + padded }
  return magnitude > 9999 ? "+" + padded : padded
}
