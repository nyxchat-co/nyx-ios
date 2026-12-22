import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import SwiftUI

extension ReminderRepeat {
  fileprivate var labelKey: L10nKey {
    switch self {
    case .none: .noteReminderRepeatNone
    case .daily: .noteReminderRepeatDaily
    case .weekly: .noteReminderRepeatWeekly
    case .monthly: .noteReminderRepeatMonthly
    }
  }
}

/// The date, the time and the repeat of a reminder. It opens on the next full hour, or on the
/// reminder the note has; a time that is not ahead is refused here with the sheet kept open.
struct NoteReminderSheet: View {
  let onSet: (NoteReminder) -> Void
  let onDismiss: () -> Void

  @State private var day: Date
  @State private var time: Date
  @State private var repeats: ReminderRepeat
  @State private var refused = false
  @State private var opened = SystemClock().currentTimeMillis
  /// The reminder the sheet opened on and the time it showed for it: setting these again changes
  /// nothing, and must not move a monthly reminder off its day.
  private let unchanged: (start: Int64, reminder: NoteReminder)?
  @Environment(\.nyxTheme) private var theme

  init(
    current: NoteReminder?, onSet: @escaping (NoteReminder) -> Void,
    onDismiss: @escaping () -> Void
  ) {
    let now = SystemClock().currentTimeMillis
    let start =
      current.flatMap { ReminderRules.nextFire(of: $0, after: now) }
      ?? ReminderRules.defaultTime(now: now)
    let date = Date(timeIntervalSince1970: Double(start) / 1_000)
    _day = State(initialValue: date)
    _time = State(initialValue: date)
    _repeats = State(initialValue: current?.repeats ?? .none)
    unchanged = current.map { (start, $0) }
    self.onSet = onSet
    self.onDismiss = onDismiss
  }

  var body: some View {
    BottomSheetModal(title: L10n.string(.noteReminderSheetTitle), onDismiss: onDismiss) {
      VStack(alignment: .leading, spacing: 0) {
        pickerRow(.noteReminderDate) {
          DatePicker(
            "", selection: $day,
            in: Calendar.current.startOfDay(
              for: Date(timeIntervalSince1970: Double(opened) / 1_000))...,
            displayedComponents: .date)
        }
        pickerRow(.noteReminderTime) {
          DatePicker("", selection: $time, displayedComponents: .hourAndMinute)
        }
        if refused {
          Text(L10n.string(.noteReminderPastTime))
            .nyxTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(theme.colors.errorText)
            .padding(.horizontal, .ui(20))
            .padding(.bottom, NyxDimensions.spacingSmall)
        }
        Text(L10n.string(.noteReminderRepeat))
          .nyxTextStyle(NyxTypography.bodyMedium.merging(fontWeight: .medium))
          .foregroundStyle(theme.colors.content)
          .padding(.horizontal, .ui(20))
          .padding(.top, NyxDimensions.spacingSmall)
        VStack(spacing: 0) {
          ForEach(ReminderRepeat.allCases, id: \.self) { choice in
            ChatTimerOption(
              label: L10n.string(choice.labelKey), isSelected: choice == repeats,
              onClick: { repeats = choice })
          }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string(.noteReminderRepeat))
        ModalButtons(
          primary: L10n.string(.noteReminderConfirm), onPrimary: confirm,
          cancel: L10n.string(.buttonCancel), onCancel: onDismiss
        )
        .padding(.horizontal, .ui(24))
        .padding(.top, NyxDimensions.spacingSmall)
        .padding(.bottom, NyxDimensions.spacingMedium)
      }
      .onChange(of: day) { refused = false }
      .onChange(of: time) { refused = false }
    }
  }

  private func pickerRow(_ label: L10nKey, @ViewBuilder picker: () -> some View) -> some View {
    HStack {
      Text(L10n.string(label))
        .nyxTextStyle(NyxTypography.bodyLarge)
        .foregroundStyle(theme.colors.content)
      Spacer(minLength: 0)
      picker()
        .labelsHidden()
        .tint(theme.colors.content.color)
    }
    .padding(.horizontal, .ui(20))
    .frame(minHeight: NyxDimensions.minTouchTarget)
  }

  private func confirm() {
    let at = ScheduleTimeSheet.moment(day: day, time: time)
    if let unchanged, at == unchanged.start, repeats == unchanged.reminder.repeats {
      onDismiss()
    } else if ReminderRules.isAcceptable(at: at, now: SystemClock().currentTimeMillis) {
      onSet(NoteReminder(at: at, repeats: repeats))
    } else {
      refused = true
    }
  }
}
