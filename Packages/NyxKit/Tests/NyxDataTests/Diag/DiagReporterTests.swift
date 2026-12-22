import Foundation
import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

@Suite(.timeLimit(.minutes(1)))
struct DiagReporterTests {
  private let database: TestDatabase
  private let folder = TemporaryFolder("DiagReporterTests")
  private let log: DiagLog
  private let transport = ScriptedDiagTransport()
  private let waited = OSAllocatedUnfairLock(initialState: [Duration]())
  private let reporter: DiagReporter

  init() throws {
    let database = try TestDatabase()
    self.database = database
    let store = DiagEventStore(database: database.database)
    let log = DiagLog(store: { store }, slotDirectory: folder.url)
    self.log = log
    let waited = waited
    reporter = DiagReporter(
      log: log, transport: transport, directory: folder.url,
      header: { (build: 7, os: 26, level: 1) }, wait: { .seconds(42) },
      sleep: { duration in waited.withLock { $0.append(duration) } })
    log.record(.wsOpen, [])
  }

  @Test("the report is sealed once: the code stays while it waits, and the log is empty")
  func sealsOnce() async throws {
    let code = try await reporter.seal()

    #expect(code.count == 11)
    #expect(reporter.pendingCode() == code)
    #expect(try await reporter.seal() == code)
    #expect(await reporter.lines().isEmpty)
  }

  @Test("a stored report is removed, and the request waited first")
  func sendsAndRemoves() async throws {
    _ = try await reporter.seal()
    transport.statuses = [201]

    try await reporter.send()

    #expect(reporter.pendingCode() == nil)
    #expect(waited.withLock { $0 } == [.seconds(42)])
    #expect(transport.sent.withLock { $0.map(\.ciphertext.count) } == [131_386])
  }

  @Test("an id the mediator has already counts as stored")
  func conflictIsStored() async throws {
    _ = try await reporter.seal()
    transport.statuses = [409]

    try await reporter.send()

    #expect(reporter.pendingCode() == nil)
  }

  @Test("a refusal keeps the report, and the next press sends the same one")
  func refusalKeepsTheReport() async throws {
    let code = try await reporter.seal()
    transport.statuses = [503, 201]

    await #expect(throws: DiagUploadError.refused(status: 503)) { try await reporter.send() }
    #expect(reporter.pendingCode() == code)
    try await reporter.send()

    let ids = transport.sent.withLock { $0.map(\.id) }
    #expect(ids.count == 2 && ids[0] == ids[1])
    #expect(reporter.pendingCode() == nil)
  }

  @Test("nothing is sent without a sealed report")
  func nothingSealed() async throws {
    await #expect(throws: DiagUploadError.nothingSealed) { try await reporter.send() }
    #expect(transport.sent.withLock { $0.isEmpty })
  }

  @Test("clear drops the log and a report that was not sent")
  func clearDropsTheReport() async throws {
    _ = try await reporter.seal()
    log.record(.wsOpen, [])

    await reporter.clear()

    #expect(reporter.pendingCode() == nil)
    #expect(await reporter.lines().isEmpty)
  }
}

/// A transport that answers each `put` with the next scripted status and keeps what it was given.
private final class ScriptedDiagTransport: DiagTransport {
  private let queue = OSAllocatedUnfairLock(initialState: [Int]())
  let sent = OSAllocatedUnfairLock(initialState: [(id: String, ciphertext: Data)]())

  var statuses: [Int] {
    get { queue.withLock { $0 } }
    set { queue.withLock { $0 = newValue } }
  }

  func put(id: String, ciphertext: Data) async throws -> Int {
    sent.withLock { $0.append((id, ciphertext)) }
    return queue.withLock { $0.isEmpty ? 201 : $0.removeFirst() }
  }
}
