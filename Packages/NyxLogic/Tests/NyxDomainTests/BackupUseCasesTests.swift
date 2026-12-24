import Foundation
import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// The four use cases over `BackupArchive`. nyx-android has no test of its own for them; each
/// checks what its class's doc says it hands the archive.
@Suite(.timeLimit(.minutes(1)))
struct BackupUseCasesTests {
  private let archive = TestBackupArchive()
  private let key = SecretBytes(copying: [UInt8](repeating: 9, count: 32))

  private func createBackup(
    settings: InMemoryStorageSettings = InMemoryStorageSettings(),
    clock: FixedClock = FixedClock(now: 1), scheduler: CountingScheduler = CountingScheduler()
  ) -> CreateBackupUseCase {
    CreateBackupUseCase(archive: archive, reminder: settings, clock: clock, scheduler: scheduler)
  }

  @Test("CreateBackupUseCase writes with the passphrase and the media choice")
  func createUsesThePassphrase() async {
    let result = await createBackup()(
      output: FakeArchiveSink(), passphrase: "correct horse", includeMedia: false)

    #expect(result == .success(TestBackupArchive.summary))
    #expect(archive.passphrase == "correct horse")
    #expect(archive.includeMedia == false)
  }

  @Test("a new backup settles the chat moves before it, and not one made while it was written")
  func createSettlesEarlierMoves() async {
    let settings = InMemoryStorageSettings()
    let create = createBackup(settings: settings, clock: FixedClock(now: 100))

    settings.setOutdatedAt(99)
    _ = await create(output: FakeArchiveSink(), passphrase: "correct horse", includeMedia: false)
    #expect(settings.outdatedAt() == nil)

    settings.setOutdatedAt(100)
    _ = await create(output: FakeArchiveSink(), passphrase: "correct horse", includeMedia: false)
    #expect(settings.outdatedAt() == 100)
  }

  @Test("RestoreBackupUseCase restores with the passphrase")
  func restoreUsesThePassphrase() async {
    let result = await RestoreBackupUseCase(archive: archive)(
      input: FakeArchiveSource(Data()), passphrase: "correct horse")

    #expect(result == .success(TestBackupArchive.summary))
    #expect(archive.passphrase == "correct horse")
  }

  @Test("RestoreFromTransferUseCase restores with the session key and leaves it to the caller")
  func restoreFromTransferUsesTheSessionKey() async {
    let result = await RestoreFromTransferUseCase(archive: archive)(
      input: FakeArchiveSource(Data()), key: key)

    #expect(result == .success(TestBackupArchive.summary))
    #expect(archive.sessionKey == [UInt8](repeating: 9, count: 32))
    #expect(key.withUnsafeBytes { Array($0) } == [UInt8](repeating: 9, count: 32))
  }

  @Test("SendTransferArchiveUseCase writes the archive with media under the session key")
  func sendUsesTheSessionKeyAndMedia() async {
    let result = await SendTransferArchiveUseCase(archive: archive)(
      output: FakeArchiveSink(), key: key)

    #expect(result == .success(TestBackupArchive.summary))
    #expect(archive.sessionKey == [UInt8](repeating: 9, count: 32))
    #expect(archive.includeMedia == true)
  }

  @Test("a failure of the archive reaches the caller as it is")
  func failureIsPassedOn() async {
    archive.result = .failed(.wrongPassphrase)

    let result = await RestoreBackupUseCase(archive: archive)(
      input: FakeArchiveSource(Data()), passphrase: "x")

    #expect(result == .failed(.wrongPassphrase))
  }
}
