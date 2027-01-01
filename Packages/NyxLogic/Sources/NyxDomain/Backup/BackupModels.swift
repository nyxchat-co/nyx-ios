import NyxFoundation

/// How far a backup or a restore has got: bytes of the archive stream moved, and records handled.
public struct BackupProgress: Sendable, Equatable {
  public var bytes: Int64
  public var records: Int64

  public init(bytes: Int64, records: Int64) {
    self.bytes = bytes
    self.records = records
  }
}

/// What a finished backup or restore carried.
public struct BackupSummary: Sendable, Equatable {
  public var records: Int64
  public var rows: Int64
  public var mediaFiles: Int
  public var bytes: Int64
  /// A backup file was written without rows of the database that could not be read.
  public var incomplete: Bool

  public init(
    records: Int64, rows: Int64, mediaFiles: Int, bytes: Int64, incomplete: Bool = false
  ) {
    self.records = records
    self.rows = rows
    self.mediaFiles = mediaFiles
    self.bytes = bytes
    self.incomplete = incomplete
  }
}

/// Why a backup or a restore did not finish.
public enum BackupFailure: Sendable, Equatable {
  /// The key did not open the archive.
  case wrongPassphrase

  /// The archive is damaged, cut short or not an archive. Nothing was kept.
  case corrupt

  /// The archive comes from a newer Nyx: update Nyx first.
  case newerSchema

  /// This install already has an account; a restore goes onto a fresh install only.
  case notFreshInstall

  /// The restore ran out of space on this phone. Nothing was kept.
  case noSpace

  /// Reading or writing the stream, the database or the files failed. `cause` names the type of
  /// the error, as a log line may say it (`errorTypeName(_:)`): an error's text can carry a path or
  /// a value, so it is not kept.
  case io(cause: String? = nil)

  /// The system took the background time back while the archive was being written.
  case interrupted

  /// The case's name, which a log line may carry.
  public var caseName: String {
    switch self {
    case .wrongPassphrase: "WrongPassphrase"
    case .corrupt: "Corrupt"
    case .newerSchema: "NewerSchema"
    case .notFreshInstall: "NotFreshInstall"
    case .noSpace: "NoSpace"
    case .io: "Io"
    case .interrupted: "Interrupted"
    }
  }

  /// `.io` for `error`, named by its type.
  public static func io(_ error: any Error) -> BackupFailure {
    .io(cause: errorTypeName(error))
  }
}

/// A backup or restore ended with a value, or with the reason it did not.
public enum BackupResult<Value: Sendable>: Sendable {
  case success(Value)
  case failed(BackupFailure)
}

extension BackupResult: Equatable where Value: Equatable {}
