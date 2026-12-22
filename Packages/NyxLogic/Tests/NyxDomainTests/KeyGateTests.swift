import Foundation
import NyxFoundation
import Testing
import os

@testable import NyxDomain

/// `KeyGate`: closed and empty until a PIN loads the keys and opens it, a refusal that is the same
/// thrown error and the same fixed log line in every build, and keys that are wiped when the gate
/// closes. Ported from nyx-android's `KeyGateTest`, all 13 cases; the log line is written at the
/// error level, which release builds keep, so the log case runs with the debug levels off as
/// well.
@Suite(.timeLimit(.minutes(1)))
struct KeyGateTests {
  private let sink = GateLogSink()

  private var gate: KeyGate { gateWith(debugLevelsEnabled: true) }

  private func gateWith(debugLevelsEnabled: Bool) -> KeyGate {
    KeyGate(log: NyxLog(.keys, sink: sink, debugLevelsEnabled: debugLevelsEnabled))
  }

  private static func bytes(_ secret: SecretBytes) -> [UInt8] {
    secret.withUnsafeBytes { Array($0) }
  }

  @Test("is closed and empty when the process starts")
  func closedAndEmptyAtStart() {
    let gate = gate

    #expect(!gate.isOpen)
    #expect(gate.isCleared)
    #expect(!gate.holdsKeys)
  }

  @Test("opens and closes")
  func opensAndCloses() throws {
    let gate = gate
    gate.load(.testKeys())
    try gate.open()
    #expect(gate.isOpen)

    gate.close()
    #expect(!gate.isOpen)
  }

  @Test("refuses to open with no keys loaded")
  func refusesToOpenWithNoKeys() {
    let gate = gate

    let failure = #expect(throws: KeyGateNoKeysError.self) { try gate.open() }

    #expect(failure?.message == "KeyGate opened with no keys")
    #expect(!gate.isOpen)
  }

  @Test("loading keys does not open the gate")
  func loadingDoesNotOpen() {
    let gate = gate
    gate.load(.testKeys())

    #expect(!gate.isOpen)
    #expect(!gate.isCleared)
    #expect(throws: KeyGateClosedError.self) { try gate.dbPassphrase() }
  }

  @Test("opening twice is harmless")
  func openingTwice() throws {
    let gate = gate
    gate.load(.testKeys())

    try gate.open()
    try gate.open()

    #expect(gate.isOpen)
  }

  @Test("hands out copies of the keys that the caller can wipe without touching the gate's")
  func handsOutCopies() throws {
    // Given
    let gate = gate
    gate.load(.testKeys())
    try gate.open()

    // When
    let first = try gate.dbPassphrase()
    first.wipe()
    let second = try gate.dbPassphrase()
    let seed = try gate.naviaSeed()

    // Then
    #expect(first !== second)
    #expect(Self.bytes(second) == Self.bytes(try UnwrappedKeys.testKeys().dbPassphrase()))
    #expect(Self.bytes(seed) == [UInt8](repeating: 0x24, count: UnwrappedKeys.keyBytes))
  }

  @Test("counts a check at the site of each read, with no refusal while open")
  func countsChecksWhileOpen() throws {
    // Given
    let gate = gate
    gate.load(.testKeys())
    try gate.open()

    // When
    _ = try gate.dbPassphrase()
    _ = try gate.dbPassphrase()
    _ = try gate.naviaSeed()

    // Then
    #expect(gate.checkCount(.databasePassphrase) == 2)
    #expect(gate.checkCount(.naviaOpen) == 1)
    #expect(gate.refusalCount() == 0)
    #expect(sink.entries.isEmpty)
  }

  @Test("refuses while closed with an error that names the site and nothing else")
  func refusesWithSiteOnly() {
    // When
    let refusal = #expect(throws: KeyGateClosedError.self) {
      try gate.requireOpen(.naviaOpen)
    }

    // Then - a thrown, catchable error, never a trap
    #expect(refusal?.site == .naviaOpen)
    #expect(refusal?.message == "Key gate closed: NAVIA_OPEN")
    #expect(refusal.map(String.init(describing:)) == "Key gate closed: NAVIA_OPEN")
    #expect(
      refusal.map { LogSanitizer.describeError($0) }
        == "KeyGateClosedError: Key gate closed: NAVIA_OPEN")
  }

  @Test("counts checks and refusals per site")
  func countsPerSite() throws {
    // Given - one site refused twice, another let through once
    let gate = gate
    for _ in 0..<2 { _ = try? gate.dbPassphrase() }
    gate.load(.testKeys())
    try gate.open()
    _ = try gate.naviaSeed()

    // Then
    #expect(gate.checkCount(.databasePassphrase) == 2)
    #expect(gate.refusalCount(.databasePassphrase) == 2)
    #expect(gate.checkCount(.naviaOpen) == 1)
    #expect(gate.refusalCount(.naviaOpen) == 0)
    #expect(gate.refusalCount() == 2)
  }

  @Test("after close both getters refuse at their sites and the stored keys are wiped")
  func afterCloseKeysAreWiped() throws {
    // Given - keys the test holds by reference
    let gate = gate
    let keys = UnwrappedKeys.testKeys()
    gate.load(keys)
    try gate.open()
    #expect(!keys.isZero)

    // When
    gate.close()

    // Then
    #expect(keys.isZero)
    #expect(gate.isCleared)
    #expect(throws: KeyGateClosedError(site: .databasePassphrase)) { try gate.dbPassphrase() }
    #expect(throws: KeyGateClosedError(site: .naviaOpen)) { try gate.naviaSeed() }
    #expect(gate.refusalCount(.databasePassphrase) == 1)
    #expect(gate.refusalCount(.naviaOpen) == 1)
  }

  @Test("loading again replaces and wipes the keys held before")
  func loadingAgainWipesTheOldKeys() {
    // Given
    let gate = gate
    let first = UnwrappedKeys.testKeys()
    gate.load(first)

    // When
    gate.load(.testKeys())

    // Then
    #expect(first.isZero)
    #expect(!gate.isCleared)
  }

  @Test("reopens only after the keys are loaded again")
  func reopensOnlyAfterLoading() throws {
    // Given - a closed session
    let gate = gate
    gate.load(.testKeys())
    try gate.open()
    gate.close()

    // When / Then
    #expect(throws: KeyGateNoKeysError.self) { try gate.open() }
    gate.load(.testKeys())
    try gate.open()
    #expect(gate.isOpen)
  }

  @Test(
    "logs each refusal as one fixed line at error level, in every build",
    arguments: [true, false])
  func logsFixedLine(debugLevelsEnabled: Bool) {
    // When
    _ = try? gateWith(debugLevelsEnabled: debugLevelsEnabled).dbPassphrase()

    // Then - the site name only, at a level release builds keep
    #expect(
      sink.entries == [
        GateLogSink.Entry(
          level: .error, category: "keys",
          message: "Key gate closed - DATABASE_PASSPHRASE refused")
      ])
  }

  // MARK: Not on Android

  @Test("names each site as Android does", arguments: KeyGate.Site.allCases)
  func siteNames(site: KeyGate.Site) {
    let names: [KeyGate.Site: String] = [
      .databasePassphrase: "DATABASE_PASSPHRASE",
      .naviaOpen: "NAVIA_OPEN",
    ]
    #expect(site.rawValue == names[site])
    #expect(KeyGateClosedError(site: site).message == "Key gate closed: \(names[site] ?? "")")
  }

  @Test(
    "hands a snapshot of the keys that a wipe leaves the gate's keys out of, and refuses with none")
  func snapshotCopies() throws {
    let gate = gate
    let refusal = #expect(throws: KeyGateNoKeysError.self) { try gate.snapshot() }
    #expect(refusal?.message == "KeyGate holds no keys")
    gate.load(.testKeys())
    try gate.open()

    let snapshot = try gate.snapshot()
    snapshot.zero()

    #expect(snapshot.isZero)
    #expect(Self.bytes(try gate.dbPassphrase()) == [UInt8](repeating: 0x42, count: 32))
  }

  @Test("counts every check made from many threads at once")
  func countsConcurrentChecks() async throws {
    let gate = gate
    gate.load(.testKeys())
    try gate.open()

    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<100 {
        group.addTask { try? gate.requireOpen(.naviaOpen) }
      }
    }

    #expect(gate.checkCount(.naviaOpen) == 100)
    #expect(gate.refusalCount() == 0)
  }

  @Test("a close that lands between the two buffers of a snapshot waits for the copy")
  func closeDuringSnapshotCopyWaits() throws {
    // The seam runs a close on another thread while the snapshot is between its two buffers, and
    // gives it a quarter second to finish. A copy made outside the lock lets the close finish
    // there and zero the seed before it is read; a copy made under it holds the close back until
    // the copy is whole.
    let closed = DispatchGroup()
    let closeFinishedMidCopy = OSAllocatedUnfairLock(initialState: false)
    let holder = OSAllocatedUnfairLock<KeyGate?>(initialState: nil)
    let gate = KeyGate(
      log: NyxLog(.keys, sink: sink, debugLevelsEnabled: true),
      duringSnapshotCopy: {
        guard let gate = holder.withLock({ $0 }) else { return }
        DispatchQueue.global().async(group: closed) { gate.close() }
        if closed.wait(timeout: .now() + 0.25) == .success {
          closeFinishedMidCopy.withLock { $0 = true }
        }
      })
    holder.withLock { $0 = gate }
    gate.load(.testKeys())

    let copy = try gate.snapshot()
    // The close the seam started has to land after the copy, so wait for it before looking
    closed.wait()
    holder.withLock { $0 = nil }

    #expect(!closeFinishedMidCopy.withLock { $0 }, "a close finished while the snapshot copied")
    #expect(Self.bytes(copy.dbPassphrase()) == [UInt8](repeating: 0x42, count: 32))
    #expect(Self.bytes(copy.naviaSeed()) == [UInt8](repeating: 0x24, count: 32))
    #expect(gate.isCleared)
    copy.zero()
  }

  @Test("never hands out a snapshot that a close tore on the way")
  func snapshotIsWholeOrRefused() async {
    // Each round races the close of the gate against the snapshot of its keys: a snapshot taken
    // is byte for byte the loaded keys, never zeros or a half of them
    let expected = Self.bytes(UnwrappedKeys.testKeys().toBlock())
    let torn = OSAllocatedUnfairLock(initialState: 0)
    let taken = OSAllocatedUnfairLock(initialState: 0)
    for _ in 0..<2_000 {
      let gate = gate
      gate.load(.testKeys())
      await withTaskGroup(of: Void.self) { group in
        group.addTask {
          guard let copy = try? gate.snapshot() else { return }
          taken.withLock { $0 += 1 }
          let block = copy.toBlock()
          if Self.bytes(block) != expected { torn.withLock { $0 += 1 } }
          block.wipe()
          copy.zero()
        }
        group.addTask { gate.close() }
      }
    }

    #expect(taken.withLock { $0 } > 0, "no round took a snapshot")
    #expect(torn.withLock { $0 } == 0)
  }
}

/// A `LogSink` that keeps every line written to it, in order.
private final class GateLogSink: LogSink {
  struct Entry: Equatable, Sendable {
    let level: NyxLog.Level
    let category: String
    let message: String
  }

  private let recorded = OSAllocatedUnfairLock(initialState: [Entry]())

  var entries: [Entry] { recorded.withLock { $0 } }

  func write(_ level: NyxLog.Level, category: String, message: String) {
    recorded.withLock { $0.append(Entry(level: level, category: category, message: message)) }
  }
}
