import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import SwiftUI

/// When to send: "Later today" and "Tomorrow morning" in one tap, and a date and a time picked in
/// two steps. A time that is not in the future is refused here with the sheet kept open, and again
/// by the use case behind it, which does not trust a screen.
///
/// `onPick` gets the time chosen, epoch millis, strictly in the future when it was chosen.
struct ScheduleTimeSheet: View {
  let onPick: (Int64) -> Void
  let onDismiss: () -> Void

  private enum Step { case presets, date, time }

  @State private var step = Step.presets
  @State private var opened = SystemClock().currentTimeMillis
  @State private var day = Date()
  @State private var time = Date()
  @State private var refused = false
  @Environment(\.nyxTheme) private var theme

  /// The time the time step opens on for `day`: the next full hour when `day` is today, 8:00 on
  /// any other day.
  nonisolated static func timeStepStart(day: Date, now: Date, calendar: Calendar = .current) -> Date
  {
    let start =
      calendar.isDate(day, inSameDayAs: now)
      ? calendar.date(byAdding: .hour, value: 1, to: now).flatMap {
        calendar.dateInterval(of: .hour, for: $0)?.start
      }
      : calendar.date(
        bySettingHour: ScheduleRules.tomorrowMorningHour, minute: 0, second: 0, of: day)
    return start ?? day
  }

  /// `day` at the hour and minute of `time`, epoch millis.
  nonisolated static func moment(day: Date, time: Date, calendar: Calendar = .current) -> Int64 {
    let clock = calendar.dateComponents([.hour, .minute], from: time)
    let at = calendar.date(
      bySettingHour: clock.hour ?? 0, minute: clock.minute ?? 0, second: 0, of: day)
    return Int64(((at ?? day).timeIntervalSince1970 * 1_000).rounded())
  }

  var body: some View {
    BottomSheetModal(title: L10n.string(.scheduleSheetTitle), onDismiss: onDismiss) {
      switch step {
      case .presets: presets
      case .date: datePicker
      case .time: timePicker
      }
    }
  }

  private var presets: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(L10n.string(.scheduleSheetExplainer))
        .nyxTextStyle(NyxTypography.bodySmall)
        .foregroundStyle(theme.colors.contentSecondary)
        .padding(.horizontal, .ui(8))
        .padding(.bottom, NyxDimensions.textGap)
      if let at = ScheduleRules.laterToday(now: opened) {
        SchedulePresetRow(
          icon: .clock, label: L10n.string(.scheduleOptionLaterToday),
          detail: ScheduledMoment.of(at, now: at).time, onClick: { pick(at) })
      }
      if let at = ScheduleRules.tomorrowMorning(now: opened) {
        SchedulePresetRow(
          icon: .sun, label: L10n.string(.scheduleOptionTomorrowMorning),
          detail: ScheduledMoment.of(at, now: at).time, onClick: { pick(at) })
      }
      SchedulePresetRow(
        icon: .calendarMonth, label: L10n.string(.scheduleOptionCustom), detail: nil,
        onClick: {
          day = Date(timeIntervalSince1970: Double(opened) / 1_000)
          step = .date
        })
    }
  }

  private var datePicker: some View {
    let today = Calendar.current.startOfDay(
      for: Date(timeIntervalSince1970: Double(opened) / 1_000))
    return VStack(alignment: .leading, spacing: 0) {
      stepTitle(.schedulePickerDateTitle)
      DatePicker("", selection: $day, in: today..., displayedComponents: .date)
        .datePickerStyle(.graphical)
        .labelsHidden()
        .tint(theme.colors.content.color)
        .padding(.horizontal, .ui(12))
      ScheduleSheetButtons(
        confirm: L10n.string(.schedulePickerNext), onBack: { step = .presets },
        onConfirm: {
          refused = false
          time = Self.timeStepStart(
            day: day, now: Date(timeIntervalSince1970: Double(opened) / 1_000))
          step = .time
        })
    }
  }

  private var timePicker: some View {
    VStack(alignment: .leading, spacing: 0) {
      stepTitle(.schedulePickerTimeTitle)
      DatePicker("", selection: $time, displayedComponents: .hourAndMinute)
        .datePickerStyle(.wheel)
        .labelsHidden()
        .frame(maxWidth: .infinity)
        .padding(.vertical, NyxDimensions.spacingMedium)
      if refused {
        Text(L10n.string(.schedulePastTime))
          .nyxTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(theme.colors.errorText)
          .padding(.horizontal, .ui(20))
      }
      ScheduleSheetButtons(
        confirm: L10n.string(.schedulePickerConfirm), onBack: { step = .date },
        onConfirm: {
          let at = Self.moment(day: day, time: time)
          if ScheduleRules.isAcceptable(at: at, now: SystemClock().currentTimeMillis) {
            onPick(at)
          } else {
            refused = true
          }
        })
    }
  }

  private func stepTitle(_ key: L10nKey) -> some View {
    Text(L10n.string(key))
      .nyxTextStyle(NyxTypography.bodyMedium.merging(fontWeight: .medium))
      .foregroundStyle(theme.colors.content)
      .padding(.horizontal, .ui(20))
  }

  /// A preset is offered only for a time that is still ahead, but the clock may have moved since
  /// the sheet opened.
  private func pick(_ at: Int64) {
    if ScheduleRules.isAcceptable(at: at, now: SystemClock().currentTimeMillis) { onPick(at) }
  }
}

/// One way of picking the time: its glyph, its name and, for a preset, the time it stands for.
private struct SchedulePresetRow: View {
  @Environment(\.nyxTheme) private var theme
  let icon: NyxIcon
  let label: String
  let detail: String?
  let onClick: () -> Void

  var body: some View {
    Button(action: onClick) {
      HStack(spacing: .ui(20)) {
        NyxIconView(icon: icon, size: NyxDimensions.iconSizeMedium)
          .foregroundStyle(theme.colors.content)
        Text(label)
          .nyxTextStyle(NyxTypography.bodyLarge)
          .foregroundStyle(theme.colors.content)
          .multilineTextAlignment(.leading)
        Spacer(minLength: 0)
        if let detail {
          Text(detail)
            .nyxTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(theme.colors.contentSecondary)
        }
      }
      .padding(.horizontal, .ui(20))
      .padding(.vertical, .ui(12))
      .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle())
  }
}

/// The step's confirmation, with Cancel under it.
struct ScheduleSheetButtons: View {
  let confirm: String
  var enabled = true
  let onBack: () -> Void
  let onConfirm: () -> Void

  var body: some View {
    ModalButtons(
      primary: confirm, enabled: enabled, onPrimary: onConfirm,
      cancel: L10n.string(.buttonCancel), onCancel: onBack
    )
    .padding(.horizontal, .ui(24))
    .padding(.top, NyxDimensions.spacingSmall)
    .padding(.bottom, NyxDimensions.spacingMedium)
  }
}
