import Foundation
import NyxArchiveFormat
import NyxDomain
import Testing
import os

@testable import NyxBackup

/// What counts the starts and stops of a security scope, as the document picker's scoped URL
/// begins and ends its access.
final class CountingScope: SecurityScopedAccess {
  private struct State {
    var starts = 0
    var stops = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let begins: Bool

  /// A scope whose `start()` answers `begins`: false for a URL that is not security-scoped.
  init(begins: Bool = true) {
    self.begins = begins
  }

  var starts: Int { state.withLock { $0.starts } }
  var stops: Int { state.withLock { $0.stops } }

  func start() -> Bool {
    state.withLock { $0.starts += 1 }
    return begins
  }

  func stop() {
    state.withLock { $0.stops += 1 }
  }
}

/// The files the archive reads and writes, and the scope of a file the user picked.
@Suite(.timeLimit(.minutes(2)))
struct FileStreamsTests {
  private let folder = TemporaryFolderForStreams()

  private func archiveFile(_ extra: [UInt8] = [1, 2, 3]) throws -> URL {
    try folder.write(ArchiveHeader.magic + extra, name: "backup.nyxa")
  }

  private func drain(_ source: FileArchiveSource) throws -> [UInt8] {
    var bytes: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 4)
    while true {
      let count = try buffer.withUnsafeMutableBytes { try source.read(into: $0) }
      if count == 0 { return bytes }
      bytes += buffer[..<count]
    }
  }

  @Test("the source gives the file's bytes and ends the scope at the end of the file")
  func readsToTheEnd() throws {
    let scope = CountingScope()
    let source = try FileArchiveSource(url: try archiveFile(), access: scope)
    #expect(scope.starts == 1)
    #expect(scope.stops == 0)

    #expect(try drain(source) == ArchiveHeader.magic + [1, 2, 3])

    #expect(scope.stops == 1)
    #expect(throws: FileArchiveError.closed) { try drain(source) }
    source.cancel()
    #expect(scope.stops == 1)
  }

  @Test("a source that is released without being read ends the scope")
  func releasedUnread() throws {
    let scope = CountingScope()
    do {
      _ = try FileArchiveSource(url: try archiveFile(), access: scope)
    }
    #expect(scope.starts == 1)
    #expect(scope.stops == 1)
  }

  @Test("cancelling the source ends the scope once and a later read fails")
  func cancelled() throws {
    let scope = CountingScope()
    let source = try FileArchiveSource(url: try archiveFile(), access: scope)

    source.cancel()
    source.cancel()

    #expect(scope.stops == 1)
    var buffer = [UInt8](repeating: 0, count: 8)
    #expect(throws: FileArchiveError.closed) {
      _ = try buffer.withUnsafeMutableBytes { try source.read(into: $0) }
    }
  }

  @Test("a file that is not an archive is refused and the scope ends before the error is thrown")
  func notAnArchive() throws {
    let scope = CountingScope()
    let url = try folder.write(Array("not an archive at all".utf8), name: "other.bin")

    #expect(throws: FileArchiveError.notAnArchive) {
      _ = try FileArchiveSource(url: url, access: scope)
    }

    #expect(scope.starts == 1)
    #expect(scope.stops == 1)
  }

  @Test("a file shorter than the magic is not an archive")
  func tooShort() throws {
    let scope = CountingScope()
    let url = try folder.write([0x4E, 0x59], name: "short.bin")
    #expect(throws: FileArchiveError.notAnArchive) {
      _ = try FileArchiveSource(url: url, access: scope)
    }
    #expect(scope.stops == 1)
  }

  @Test("a file that is not there is refused and the scope ends")
  func missingFile() {
    let scope = CountingScope()
    let url = folder.url.appending(path: "missing.nyxa")

    #expect(throws: (any Error).self) { _ = try FileArchiveSource(url: url, access: scope) }

    #expect(scope.starts == 1)
    #expect(scope.stops == 1)
  }

  @Test("a read that fails ends the scope")
  func failingRead() throws {
    let scope = CountingScope()
    // A directory opens for reading and fails at the first read
    let source = try FileArchiveSource(url: folder.url, access: scope, requireMagic: false)

    var buffer = [UInt8](repeating: 0, count: 8)
    #expect(throws: FileArchiveError.self) {
      _ = try buffer.withUnsafeMutableBytes { try source.read(into: $0) }
    }

    #expect(scope.stops == 1)
  }

  @Test("a URL that is not security-scoped begins no access, so nothing is stopped")
  func unscopedUrl() throws {
    let scope = CountingScope(begins: false)
    let source = try FileArchiveSource(url: try archiveFile(), access: scope)
    _ = try drain(source)
    source.cancel()
    #expect(scope.starts == 1)
    #expect(scope.stops == 0)
  }

  @Test("the scope is ended exactly once on every path, counted over all of them")
  func everyPathEndsTheScopeOnce() throws {
    let scopes = (0..<5).map { _ in CountingScope() }
    let file = try archiveFile()
    _ = try drain(try FileArchiveSource(url: file, access: scopes[0]))  // the end
    try FileArchiveSource(url: file, access: scopes[1]).cancel()  // a cancel
    _ = try FileArchiveSource(url: file, access: scopes[2])  // a release
    // a refusal
    _ = try? FileArchiveSource(url: folder.url.appending(path: "x"), access: scopes[3])
    _ = try? FileArchiveSource(  // a file that is no archive
      url: try folder.write([0, 0, 0, 0, 0, 0, 0, 0, 0], name: "zero.bin"), access: scopes[4])

    for scope in scopes {
      #expect(scope.starts == 1)
      #expect(scope.stops == 1)
    }
  }

  @Test(
    "a backup written to a file restores from that file, and the scope is ended after the restore")
  func fileToFileRoundTrip() async throws {
    let source = try BackupKit(prefs: BackupPrefs(strings: ["display_name": "Alice"]))
    let target = try BackupKit()
    defer {
      source.close()
      target.close()
    }
    try await Seed.populate(source, whistle: false)
    let url = folder.url.appending(path: "export.nyxa")
    let sink = try FileArchiveSink(url: url)
    let created = await BackupArchiveImpl(exporter: source.exporter(), importer: source.importer())
      .create(output: sink, source: BackupKit.key(), includeMedia: true, progress: { _ in })
    guard case .success = created else {
      Issue.record("the backup failed: \(created)")
      return
    }

    let scope = CountingScope()
    let restored = await BackupArchiveImpl(exporter: target.exporter(), importer: target.importer())
      .restore(
        input: try FileArchiveSource(url: url, access: scope), source: BackupKit.key(),
        progress: { _ in })

    guard case .success = restored else {
      Issue.record("the restore failed: \(restored)")
      return
    }
    #expect(scope.starts == 1)
    #expect(scope.stops == 1)
    #expect(try await target.count("conversations") == 2)
  }

  // MARK: The sink

  @Test("the sink writes the file, flushes it on close and keeps it private to the app")
  func sinkWrites() throws {
    let url = folder.url.appending(path: "out.nyxa")
    let sink = try FileArchiveSink(url: url)

    try sink.write([1, 2, 3])
    try sink.write([4, 5])
    try sink.close()
    try sink.close()

    #expect(try Data(contentsOf: url) == Data([1, 2, 3, 4, 5]))
    let attributes = try FileManager.default.attributesOfItem(
      atPath: url.path(percentEncoded: false))
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    #expect(throws: FileArchiveError.closed) { try sink.write([6]) }
  }

  @Test("discarding the sink removes the file")
  func sinkDiscards() throws {
    let url = folder.url.appending(path: "gone.nyxa")
    let sink = try FileArchiveSink(url: url)
    try sink.write([1])

    sink.discard()

    #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
  }

  @Test("a sink for a path that cannot be created throws")
  func sinkRefused() {
    #expect(throws: FileArchiveError.self) {
      _ = try FileArchiveSink(url: folder.url.appending(path: "no/such/dir/out.nyxa"))
    }
  }
}

/// A temporary folder for the file tests, removed with the value.
final class TemporaryFolderForStreams: Sendable {
  let url: URL

  init() {
    url = FileManager.default.temporaryDirectory.appending(
      path: "NyxBackupStreams-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: url)
  }

  func write(_ bytes: [UInt8], name: String) throws -> URL {
    let file = url.appending(path: name, directoryHint: .notDirectory)
    try Data(bytes).write(to: file)
    return file
  }
}

extension FileArchiveSink {
  fileprivate func write(_ bytes: [UInt8]) throws {
    try bytes.withUnsafeBytes { try write($0) }
  }
}
