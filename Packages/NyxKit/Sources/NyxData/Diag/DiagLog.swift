import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxPersistence
import os

/// The app's diagnostic log: events built by navia from a code and integers, held in memory and
/// written to its table every 30 seconds or 50 events, 1,500 events or 7 days at most.
/// Nothing leaves the phone from here: a report is sealed and sent only when the user presses the
/// button (`DiagReporter`).
///
/// - The table sits in the encrypted database, so the log is under the PIN. While the session is
///   locked its events wait in memory, at most 500.
/// - A crash line is written to a plain file instead (`CrashSlot`), since the process that learns
///   of a crash starts before the PIN. It holds frames only; the next flush after an unlock takes
///   it into the table and removes it.
public final class DiagLog: DiagRecording {
  static let flushInterval: Duration = .seconds(30)
  static let flushBatch = 50
  static let ringCapacity = 500
  static let keptEvents = 1_500
  static let keptSeconds = Int64(DiagnosticsLog.retentionDays) * 86_400

  private struct State {
    var ring: [(t: Int64, line: String)] = []
    var next: UInt32 = 0
    var previous: Date?
    var dropped: UInt32 = 0
    var flushQueued = false
  }

  private let store: @Sendable () -> DiagEventStore?
  private let slot: CrashSlot
  private let now: @Sendable () -> Date
  private let run = UInt32.random(in: 0..<UInt32.max)
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let flushing = AsyncLock()

  /// - Parameters:
  ///   - store: the table, or nil while the session's graph is not built.
  ///   - slotDirectory: where the crash slot's file lives.
  public init(
    store: @escaping @Sendable () -> DiagEventStore?, slotDirectory: URL,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.store = store
    slot = CrashSlot(directory: slotDirectory)
    self.now = now
  }

  /// Records an event: `fields` are the integers of the code's row in navia's table.
  public func record(_ code: DiagCode, _ fields: [DiagField]) {
    let moment = now()
    let queueFlush = state.withLock { state -> Bool in
      let gap = state.previous.map { moment.timeIntervalSince($0) } ?? 0
      state.previous = moment
      let line = try? diagLine(
        code: code, fields: fields, n: state.next, tSecs: UInt64(Self.seconds(moment)),
        sincePrevMs: UInt64(max(gap, 0) * 1_000), run: run)
      guard let line else {
        state.dropped += 1
        return false
      }
      state.next += 1
      state.ring.append((t: Self.floored(moment), line: line))
      if state.ring.count > Self.ringCapacity {
        state.ring.removeFirst()
        state.dropped += 1
      }
      guard state.ring.count >= Self.flushBatch, !state.flushQueued else { return false }
      state.flushQueued = true
      return true
    }
    if queueFlush { Task { await flush() } }
  }

  /// Records a crash, hang or memory kill that an earlier process left, as MetricKit reports it
  /// at `moment`: with its frames, in the crash slot.
  public func recordCrash(
    _ code: DiagCode, _ fields: [DiagField], frames: [String], at moment: Date
  ) {
    let line = try? diagCrashLine(
      code: code, fields: fields, frames: frames, n: 0, tSecs: UInt64(Self.seconds(moment)),
      sincePrevMs: 0, run: run &+ 1)
    guard let line else {
      state.withLock { $0.dropped += 1 }
      return
    }
    slot.append(line)
    Task { await flush() }
  }

  /// Starts the 30-second flush; it ends with the process.
  public func start() {
    Task {
      while !Task.isCancelled {
        try? await Task.sleep(for: Self.flushInterval)
        await flush()
      }
    }
  }

  /// Writes what waits in memory and in the crash slot to the table, when the table is open.
  public func flush() async {
    guard let store = store() else { return }
    try? await flushing.withLock {
      let held = slot.lines()
      let recovered = held.filter { diagLineValid(line: $0) }
      let batch = state.withLock { state in
        state.flushQueued = false
        defer { state.ring.removeAll() }
        return recovered.map { (t: Self.floored(now()), line: $0) } + state.ring
      }
      guard !batch.isEmpty || !held.isEmpty else { return }
      do {
        try await store.append(batch)
        slot.drop(held.count)
        try await store.sweep(before: Self.seconds(now()) - Self.keptSeconds, keep: Self.keptEvents)
      } catch {
        state.withLock { state in
          let waiting = batch.filter { entry in !recovered.contains(entry.line) } + state.ring
          state.dropped += UInt32(max(waiting.count - Self.ringCapacity, 0))
          state.ring = Array(waiting.suffix(Self.ringCapacity))
        }
      }
    }
  }

  /// The stored lines, oldest first, after a flush; empty while the table is closed.
  public func lines() async -> [String] {
    await flush()
    return (try? await store()?.lines()) ?? []
  }

  /// Seals the log into a report and clears it, so two reports share no event.
  ///
  /// - Throws: `DiagError` from navia; `DiagLogError.closed` while the table is closed.
  public func seal(platform: UInt8, build: UInt32, os: UInt16, level: UInt8) async throws
    -> DiagSealed
  {
    await flush()
    guard let store = store() else { throw DiagLogError.closed }
    let lines = try await store.lines()
    let dropped = state.withLock { $0.dropped }
    let sealed = try diagSeal(
      meta: DiagMeta(
        platform: platform, build: build, os: os, level: level, dropped: dropped), lines: lines)
    try await store.clear()
    state.withLock { $0.dropped = 0 }
    return sealed
  }

  /// Drops what waits outside the table: the memory and the crash slot. The wipe calls it, whose
  /// table went with the database.
  public func forget() {
    slot.clear()
    state.withLock { $0 = State() }
  }

  /// Empties the log: the table, the memory and the crash slot.
  public func clear() async {
    slot.clear()
    state.withLock { state in
      state.ring.removeAll()
      state.dropped = 0
    }
    try? await store()?.clear()
  }

  private static func seconds(_ moment: Date) -> Int64 {
    max(Int64(moment.timeIntervalSince1970), 0)
  }

  private static func floored(_ moment: Date) -> Int64 {
    let seconds = seconds(moment)
    return seconds - seconds % 600
  }
}

public enum DiagLogError: Error, Sendable, Equatable {
  /// The table is not open: the session is locked.
  case closed
}
