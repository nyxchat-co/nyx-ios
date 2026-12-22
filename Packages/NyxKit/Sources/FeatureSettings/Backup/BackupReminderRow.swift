import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The texts of the backup reminder's row and sheet, which the screen and the tests share.
enum BackupReminderCopy {
  /// The label of an interval.
  static func label(_ interval: BackupReminderInterval) -> String {
    switch interval {
    case .off: L10n.string(.backupReminderOff)
    case .weekly: L10n.string(.backupReminderWeekly)
    case .monthly: L10n.string(.backupReminderMonthly)
    }
  }
}

/// "Remind me to back up: Off, Weekly or Monthly", the last row of Settings, Backup and transfer:
/// nyx-android's `BackupReminderRow`, which also draws the sheet it opens; here the screen draws
/// that over the tab (`BackupReminderSheet`).
struct BackupReminderRow: View {
  let interval: BackupReminderInterval?
  let onClick: () -> Void

  var body: some View {
    SettingsRow(
      label: L10n.string(.backupReminderLabel),
      onClick: onClick,
      onClickLabel: L10n.string(.backupReminderLabel),
      supportingText: L10n.string(.backupReminderDescription),
      value: interval.map(BackupReminderCopy.label)
    )
  }
}

/// The sheet that picks the interval: Android's `ChoiceSheet` of `BackupReminderRow`.
struct BackupReminderSheet: View {
  let selected: BackupReminderInterval?
  let onSelect: (BackupReminderInterval) -> Void
  let onDismiss: () -> Void

  var body: some View {
    ChoiceSheet(
      title: L10n.string(.backupReminderLabel),
      choices: BackupReminderInterval.allCases.map {
        Choice(value: $0, label: BackupReminderCopy.label($0))
      },
      selected: selected,
      onSelect: onSelect,
      onDismiss: onDismiss
    )
  }
}
