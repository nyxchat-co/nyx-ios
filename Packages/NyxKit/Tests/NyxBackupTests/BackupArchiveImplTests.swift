import Foundation
import NyxDomain
import Testing

@testable import NyxBackup

/// `BackupArchiveImpl`: what the exporter and the importer throw becomes a typed result, and the
/// streams it is given are closed once whichever way the call ends.
@Suite(.timeLimit(.minutes(2)))
final class BackupArchiveImplTests {
  private let source: BackupKit
  private let target: BackupKit

  init() throws {
    source = try BackupKit(prefs: BackupPrefs(strings: ["display_name": "Alice"]))
    target = try BackupKit()
  }

  deinit {
    source.close()
    target.close()
  }

  private func archive(_ kit: BackupKit) -> BackupArchiveImpl {
    BackupArchiveImpl(exporter: kit.exporter(), importer: kit.importer())
  }

  @Test("a backup succeeds with the summary of what it wrote, and closes the sink once")
  func createSucceeds() async throws {
    try await Seed.populate(source, whistle: true)
    let sink = MemorySink()

    let result = await archive(source).create(
      output: sink, source: BackupKit.key(), includeMedia: true, progress: { _ in })

    guard case .success(let summary) = result else {
      Issue.record("expected success, got \(result)")
      return
    }
    #expect(summary.bytes == Int64(sink.bytes.count))
    #expect(summary.rows > 0)
    #expect(summary.mediaFiles == 1)
    #expect(summary.records > 0)
    #expect(sink.closes == 1)
  }

  @Test("a backup whose scope cannot be decided writes no rows, fails, and closes the sink once")
  func createFailsClosed() async throws {
    source.navia.put("pending_whistles", "n", "not json")
    let sink = MemorySink()

    let result = await archive(source).create(
      output: sink, source: BackupKit.key(), includeMedia: true, progress: { _ in })

    #expect(result == .failed(.io(cause: "ExportScopeError")))
    #expect(sink.closes == 1)
    // Only the header and the first segment of the stream head: no record was written
    #expect(sink.bytes.count < 200)
  }

  @Test("a restore under the wrong passphrase answers the typed failure and changes nothing")
  func restoreWrongPassphrase() async throws {
    try await Seed.populate(source, whistle: false)
    let bytes = try await source.backup()

    let result = await archive(target).restore(
      input: MemorySource(bytes), source: BackupKit.key("not it"), progress: { _ in })

    #expect(result == .failed(.wrongPassphrase))
    #expect(target.onboarding.clearAllCalls == 0)
  }

  @Test("a restore of garbage answers corrupt, and one onto a used install answers not fresh")
  func restoreRefusals() async throws {
    let garbage = [UInt8](repeating: 0x41, count: 500)
    #expect(
      await archive(target).restore(
        input: MemorySource(garbage), source: BackupKit.key(), progress: { _ in })
        == .failed(.corrupt))

    try await Seed.populate(source, whistle: false)
    let bytes = try await source.backup()
    target.users.setupComplete = true
    #expect(
      await archive(target).restore(
        input: MemorySource(bytes), source: BackupKit.key(), progress: { _ in })
        == .failed(.notFreshInstall))
  }

  @Test("a backup whose task is already cancelled fails, wakes the sink and closes it once")
  func createCancelledBeforeItStarts() async throws {
    try await Seed.populate(source, whistle: false)
    let sink = MemorySink()
    let impl = archive(source)

    let task = Task {
      // Wait for the cancel below, so the call starts with its task cancelled
      while !Task.isCancelled { await Task.yield() }
      return await impl.create(
        output: sink, source: BackupKit.key(), includeMedia: true, progress: { _ in })
    }
    task.cancel()
    let result = await task.value

    guard case .failed(.io) = result else {
      Issue.record("expected an I/O failure, got \(result)")
      return
    }
    #expect(sink.cancels == 1)
    #expect(sink.closes == 1)
  }

  @Test("the recovery of an interrupted restore reads the flag and wipes through the importer")
  func recovery() async throws {
    let impl = archive(target)
    #expect(!impl.recovery.isPending())

    try target.marker.set()
    #expect(impl.recovery.isPending())
    try await impl.recovery.recover()

    #expect(!target.marker.pending)
  }
}
