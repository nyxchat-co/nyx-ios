import NyxDomain
import NyxL10n

/// The text each failure shows, which the backup and transfer screens and Welcome's notice share:
/// nyx-android's `BackupFailure.messageRes()` and `TransferFailure.messageRes()`.
public enum BackupFailureText {
  /// The text a failed restore shows.
  public static func key(for failure: BackupFailure) -> L10nKey {
    switch failure {
    case .wrongPassphrase: .backupErrorWrongPassphrase
    case .corrupt: .backupErrorCorrupt
    case .newerSchema: .backupErrorNewer
    case .notFreshInstall: .backupErrorNotFresh
    case .noSpace: .backupErrorNoSpace
    case .io: .backupErrorIo
    case .interrupted: .backupErrorInterrupted
    }
  }

  /// The text a failed phone-to-phone transfer shows.
  public static func key(for failure: DeviceTransferFailure) -> L10nKey {
    switch failure {
    case .invalidQr: .transferErrorInvalidQr
    case .expired: .transferErrorExpired
    case .noNetwork: .transferErrorNoNetwork
    case .unreachable, .refused: .transferErrorUnreachable
    case .authFailed: .transferErrorAuthFailed
    case .sasRejected: .transferErrorSasRejected
    case .protocolViolation: .transferErrorProtocol
    case .peerClosed: .transferErrorPeerClosed
    case .timedOut: .transferErrorTimedOut
    case .cancelled: .transferErrorCancelled
    case .io: .transferErrorIo
    }
  }

  /// The text of a notice Welcome shows once: nyx-android's `WelcomeScreen` mapping, which shows a
  /// phone that was erased as the transfer's done title.
  public static func key(for notice: RestoreNotice) -> L10nKey {
    switch notice {
    case .backup(let failure): key(for: failure)
    case .transfer(let failure): key(for: failure)
    case .phoneErased: .transferSendDoneTitle
    case .linkUnfinished: .linkJoinUnfinished
    case .linkNoSpace: .backupErrorNoSpace
    }
  }
}
