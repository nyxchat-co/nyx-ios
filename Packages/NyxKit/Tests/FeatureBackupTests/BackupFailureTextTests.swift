import NyxDomain
import NyxL10n
import Testing

@testable import FeatureBackup
@testable import NyxDesignSystem

/// The text each failure shows, as nyx-android's `messageRes()` maps them. nyx-android has no test
/// of its own for them.
@Suite
struct BackupFailureTextTests {
  @Test("each backup failure has the text of its own")
  func backupFailures() {
    let keys: [(BackupFailure, L10nKey)] = [
      (.wrongPassphrase, .backupErrorWrongPassphrase), (.corrupt, .backupErrorCorrupt),
      (.newerSchema, .backupErrorNewer), (.notFreshInstall, .backupErrorNotFresh),
      (.noSpace, .backupErrorNoSpace), (.io(), .backupErrorIo), (.io(cause: "x"), .backupErrorIo),
    ]

    for (failure, key) in keys {
      #expect(BackupFailureText.key(for: failure) == key)
    }
  }

  @Test("each transfer failure has the text of its own")
  func transferFailures() {
    let keys: [DeviceTransferFailure: L10nKey] = [
      .invalidQr: .transferErrorInvalidQr, .expired: .transferErrorExpired,
      .noNetwork: .transferErrorNoNetwork, .unreachable: .transferErrorUnreachable,
      .refused: .transferErrorUnreachable,
      .authFailed: .transferErrorAuthFailed, .sasRejected: .transferErrorSasRejected,
      .protocolViolation: .transferErrorProtocol, .peerClosed: .transferErrorPeerClosed,
      .timedOut: .transferErrorTimedOut, .cancelled: .transferErrorCancelled,
      .io: .transferErrorIo,
    ]

    #expect(Set(keys.keys) == Set(DeviceTransferFailure.allCases))
    for (failure, key) in keys {
      #expect(BackupFailureText.key(for: failure) == key)
    }
  }

  @Test("each send failure has the text of its own")
  func sendFailures() {
    #expect(SendTransferFailure.transfer(.expired).textKey == .transferErrorExpired)
    #expect(SendTransferFailure.archive.textKey == .transferErrorArchive)
    #expect(SendTransferFailure.noAcknowledgement.textKey == .transferErrorNoAck)
    #expect(SendTransferFailure.retireFailed.textKey == .transferErrorRetire)
  }

  @Test("a notice shows the text of its failure, and an erased phone the transfer's done title")
  func notices() {
    #expect(BackupFailureText.key(for: RestoreNotice.backup(.corrupt)) == .backupErrorCorrupt)
    #expect(
      BackupFailureText.key(for: RestoreNotice.transfer(.timedOut)) == .transferErrorTimedOut)
    #expect(BackupFailureText.key(for: RestoreNotice.phoneErased) == .transferSendDoneTitle)
  }
}
