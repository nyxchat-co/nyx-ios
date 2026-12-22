import NyxFoundation

extension NyxLog.Category {
  /// Backup, restore and phone-to-phone transfer.
  public static let backup = NyxLog.Category("backup")
}

/// What a restore that was cut off (the process died, the phone lost power) left behind: the port
/// of nyx-android's `RestoreRecovery`. The archive marks a restore as pending before it writes
/// anything and clears the mark once setup completed or everything written was undone.
public protocol RestoreRecovery: Sendable {
  /// True while a restore's `restore_pending` mark is set. Reads a flag; opens nothing.
  func isPending() -> Bool

  /// Undoes an interrupted restore. Needs the key gate open, so it cannot run before the PIN.
  func recover() async throws
}

/// Wipes the leftovers of an interrupted restore, once the key gate is open: right after the PIN is
/// set during onboarding, and at every unlock. Does nothing when no restore is pending, and never
/// throws: a recovery that fails leaves the mark set, and the next call tries again.
public struct RecoverInterruptedRestoreUseCase: Sendable {
  private let recovery: any RestoreRecovery
  private let log: NyxLog

  public init(recovery: any RestoreRecovery) {
    self.init(recovery: recovery, log: NyxLog(.backup))
  }

  init(recovery: any RestoreRecovery, log: NyxLog) {
    self.recovery = recovery
    self.log = log
  }

  /// - Throws: `CancellationError` when the recovery was cancelled, as Android rethrows its
  ///   `CancellationException`; nothing else.
  public func callAsFunction() async throws(CancellationError) {
    do {
      if recovery.isPending() { try await recovery.recover() }
    } catch let error as CancellationError {
      throw error
    } catch {
      log.warning("Interrupted restore not recovered: \(errorTypeName(error))")
    }
  }
}
