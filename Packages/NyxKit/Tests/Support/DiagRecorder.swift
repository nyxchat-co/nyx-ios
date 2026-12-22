@preconcurrency import Navia
import NyxNavia
import os

/// Takes the place of the diagnostic log and keeps what it is told, for the tests of the call
/// sites. `Diag` holds one destination for the whole process, so a suite that installs one runs
/// serialized and reads only the codes it provokes.
public final class DiagRecorder: DiagRecording {
  private let heard = OSAllocatedUnfairLock<[(code: DiagCode, fields: [DiagField])]>(
    initialState: [])

  public init() {
    Diag.install(self)
  }

  public func record(_ code: DiagCode, _ fields: [DiagField]) {
    heard.withLock { $0.append((code, fields)) }
  }

  /// The values of the events of `code`, in the order of their fields, oldest first.
  public func values(of code: DiagCode) -> [[Int]] {
    heard.withLock { events in
      events.filter { $0.code == code }.map { $0.fields.map { Int($0.value) } }
    }
  }
}
