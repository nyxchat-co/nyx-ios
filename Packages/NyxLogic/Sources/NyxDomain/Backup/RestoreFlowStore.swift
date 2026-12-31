/// How the user chose to bring an account onto this phone.
public enum RestoreMode: Sendable, Equatable {
  case fromFile
  case fromTransfer
  /// This phone is a linked device of an account whose main device is another phone.
  case linkDevice
}

/// What Welcome tells the user once: why the last restore did not end in an account, or that the
/// phone was erased.
public enum RestoreNotice: Sendable, Equatable {
  case backup(BackupFailure)
  case transfer(DeviceTransferFailure)

  /// This phone was erased after its account moved to another one; Welcome opened afterwards.
  case phoneErased

  /// A join as a linked device did not finish, and this phone erased what it had of it.
  case linkUnfinished

  /// The same, because this phone had no room for the account.
  case linkNoSpace
}

/// The restore the user picked on Welcome, carried in memory through PIN setup as
/// `PendingInviteStore` carries an invite: nothing reaches disk, a log or a saved state. After the
/// PIN, `mode` sends the user to the restore screen instead of the profile steps; a failed restore
/// leaves a `notice` for Welcome to show.
public final class RestoreFlowStore: Sendable {
  private let modeCell = StateCell<RestoreMode?>(nil)
  private let noticeCell = StateCell<RestoreNotice?>(nil)

  public init() {}

  /// The restore chosen on Welcome; nil when none is.
  public var mode: RestoreMode? { modeCell.value }

  /// `mode`, the current value first and then each change.
  public func observeMode() -> AsyncStream<RestoreMode?> { modeCell.observe() }

  /// Why the last restore did not end in an account, until dismissed.
  public var notice: RestoreNotice? { noticeCell.value }

  /// `notice`, the current value first and then each change.
  public func observeNotice() -> AsyncStream<RestoreNotice?> { noticeCell.observe() }

  /// The user chose `mode` on Welcome; clears an older notice.
  public func choose(_ mode: RestoreMode) {
    noticeCell.value = nil
    modeCell.value = mode
  }

  /// The restore ended for `notice`'s reason: back to Welcome with it.
  public func fail(_ notice: RestoreNotice) {
    modeCell.value = nil
    noticeCell.value = notice
  }

  /// The restore finished or the user left the flow.
  public func clear() {
    modeCell.value = nil
  }

  public func dismissNotice() {
    noticeCell.value = nil
  }
}
