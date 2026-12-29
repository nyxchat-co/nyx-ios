import Foundation
@preconcurrency import Navia
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

@Suite(.timeLimit(.minutes(1)))
struct DiagLogTests {
  private static let moment = Date(timeIntervalSince1970: 1_765_540_934)
  private static let close = DiagField(key: .close, value: 1006)
  private static let by = DiagField(key: .by, value: 1)

  private let database: TestDatabase
  private let folder = TemporaryFolder("DiagLogTests")
  private let open = OSAllocatedUnfairLock(initialState: true)
  private let log: DiagLog

  init() throws {
    let database = try TestDatabase()
    self.database = database
    let open = open
    let store = DiagEventStore(database: database.database)
    log = DiagLog(
      store: { open.withLock { $0 } ? store : nil }, slotDirectory: folder.url,
      now: { Self.moment })
  }

  private func stored() async throws -> [String] {
    try await DiagEventStore(database: database.database).lines()
  }

  @Test("an event is written as navia's line, its time floored to ten minutes")
  func writesTheLineOfAnEvent() async throws {
    log.record(.wsClose, [Self.close, Self.by])
    await log.flush()

    let lines = try await stored()
    #expect(lines.count == 1)
    #expect(diagLineValid(line: lines[0]))
    #expect(lines[0].contains(#""t":1765540800"#))
    #expect(lines[0].contains(#""c":"ws.close""#))
  }

  @Test("an event with a field the code does not take is dropped, and counted in the report")
  func dropsAnEventTheTableRefuses() async throws {
    log.record(.wsClose, [DiagField(key: .cold, value: 1)])
    log.record(.wsClose, [Self.close, Self.by])

    let sealed = try await log.seal(platform: 1, build: 7, os: 26, level: 0)

    #expect(sealed.events == 1)
    #expect(sealed.dropped == 1)
  }

  @Test("a forgotten log hands the next table nothing of what waited")
  func forgetDropsWhatWaits() async throws {
    open.withLock { $0 = false }
    log.record(.wsClose, [Self.close, Self.by])
    log.recordCrash(.crashHang, [], frames: ["Nyx+0x10"], at: Self.moment)

    log.forget()
    open.withLock { $0 = true }
    await log.flush()

    #expect(try await stored().isEmpty)
  }

  @Test("events wait in memory while the table is closed, and are written when it opens")
  func waitsForTheTable() async throws {
    open.withLock { $0 = false }
    log.record(.wsOpen, [])
    await log.flush()
    #expect(try await stored().isEmpty)

    open.withLock { $0 = true }
    await log.flush()

    #expect(try await stored().count == 1)
  }

  @Test("a crash goes to the plain slot, and the next flush moves it to the table")
  func crashSlot() async throws {
    open.withLock { $0 = false }
    log.recordCrash(
      .crashNative, [DiagField(key: .kind, value: 11)], frames: ["Nyx+0x1f3a", "NyxKit+0x20"],
      at: Self.moment)
    let slot = folder.url.appending(path: "diag/crash")
    #expect(FileManager.default.fileExists(atPath: slot.path(percentEncoded: false)))
    #expect(try await stored().isEmpty)

    open.withLock { $0 = true }
    await log.flush()

    let lines = try await stored()
    #expect(lines.count == 1)
    #expect(lines[0].contains(#""c":"crash.native""#))
    #expect(lines[0].contains("Nyx+0x1f3a"))
    #expect(!FileManager.default.fileExists(atPath: slot.path(percentEncoded: false)))
  }

  @Test("a seal reports the lines, then empties the log so two reports share no event")
  func sealEmptiesTheLog() async throws {
    log.record(.wsOpen, [])
    log.record(.wsClose, [Self.close, Self.by])

    let sealed = try await log.seal(platform: 1, build: 7, os: 26, level: 1)

    #expect(sealed.events == 2)
    #expect(sealed.id.count == 10)
    #expect(sealed.displayId.count == 11)
    #expect(sealed.ciphertext.count == 131_386)
    #expect(try await stored().isEmpty)
    #expect(await log.lines().isEmpty)
  }

  @Test("a seal while the table is closed fails and keeps what waits")
  func sealNeedsTheTable() async throws {
    log.record(.wsOpen, [])
    open.withLock { $0 = false }

    await #expect(throws: DiagLogError.closed) {
      try await log.seal(platform: 1, build: 7, os: 26, level: 1)
    }

    open.withLock { $0 = true }
    #expect(await log.lines().count == 1)
  }

  @Test("the log keeps the newest 1,500 events")
  func keepsTheNewest() async throws {
    for _ in 0..<16 {
      for _ in 0..<100 { log.record(.wsOpen, []) }
      await log.flush()
    }

    #expect(try await stored().count == DiagLog.keptEvents)
  }

  @Test("clear empties the table, the memory and the crash slot")
  func clears() async throws {
    log.record(.wsOpen, [])
    await log.flush()
    log.record(.wsOpen, [])
    log.recordCrash(.crashHang, [], frames: [], at: Self.moment)

    await log.clear()
    await log.flush()

    #expect(try await stored().isEmpty)
  }
}
