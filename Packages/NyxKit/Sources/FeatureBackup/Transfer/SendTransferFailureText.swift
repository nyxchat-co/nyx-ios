import NyxDesignSystem
import NyxL10n

extension SendTransferFailure {
  /// The text the old phone's screen shows for how its transfer ended: nyx-android's
  /// `SendFailure.messageRes()`.
  var textKey: L10nKey {
    switch self {
    case .transfer(let failure): BackupFailureText.key(for: failure)
    case .archive: .transferErrorArchive
    case .noAcknowledgement: .transferErrorNoAck
    case .retireFailed: .transferErrorRetire
    }
  }
}
