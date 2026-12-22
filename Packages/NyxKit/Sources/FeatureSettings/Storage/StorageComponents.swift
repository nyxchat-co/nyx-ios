import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// One option of a `ChoiceSheet`.
struct Choice<Value: Hashable>: Identifiable {
  let value: Value
  let label: String

  var id: Value { value }
}

/// A bottom sheet that picks exactly one of a few options, shaped like the lock-timeout sheet: the
/// same chrome, the same selection mark, announced as one radio group.
struct ChoiceSheet<Value: Hashable>: View {
  let title: String
  let choices: [Choice<Value>]
  let selected: Value?
  let onSelect: (Value) -> Void
  let onDismiss: () -> Void

  var body: some View {
    BottomSheetModal(title: title, onDismiss: onDismiss) {
      VStack(spacing: NyxDimensions.spacingXSmall) {
        ForEach(choices) { choice in
          LockTimeoutItem(label: choice.label, isSelected: choice.value == selected) {
            onSelect(choice.value)
          }
        }
      }
      .frame(maxWidth: .infinity)
      // Android's `selectableGroup()`: the rows are one group of choices, under the sheet's
      // title header.
      .accessibilityElement(children: .contain)
    }
  }
}

/// The confirmation every deleting action asks: what will happen, then, always, that it is only
/// this phone ("Only from this phone. Others in the chat keep their copies."): nyx-android's
/// `StorageConfirmSheet`.
struct StorageConfirmSheet: View {
  let title: String
  let message: String
  let confirmLabel: String
  let onConfirm: () -> Void
  let onDismiss: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    BottomSheetModal(title: title, onDismiss: onDismiss) {
      VStack(alignment: .leading, spacing: NyxDimensions.sectionGap) {
        VStack(alignment: .leading, spacing: NyxDimensions.paragraphGap) {
          Text(message)
            .settingsTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(
              theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.secondaryAlpha))
          Text(L10n.string(.storageConfirmOnlyHere))
            .settingsTextStyle(NyxTypography.titleSmall)
            .foregroundStyle(theme.colorScheme.onSurface)
        }
        ModalButtons(
          primary: confirmLabel, onPrimary: onConfirm,
          cancel: L10n.string(.storageConfirmCancel), onCancel: onDismiss)
      }
      .padding(.horizontal, NyxDimensions.spacingSmall)
    }
  }
}

/// A label and its size, read as one sentence by a screen reader.
struct UsageLine: View {
  let label: String
  let size: String

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    HStack(spacing: 0) {
      Text(label)
        .settingsTextStyle(NyxTypography.titleMedium)
        .foregroundStyle(theme.colorScheme.onSurface)
      Spacer(minLength: 0)
      Text(size)
        .settingsTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(
          theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.supportingAlpha))
    }
    .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
    .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(label), \(size)")
  }
}

/// The texts of the Storage screens, which the screens and the tests share.
enum StorageCopy {
  /// The label of an age in "Delete media older than...".
  static func label(_ age: MediaAge) -> String {
    switch age {
    case .days30: L10n.string(.storageAge30Days)
    case .days90: L10n.string(.storageAge90Days)
    case .year1: L10n.string(.storageAge1Year)
    case .all: L10n.string(.storageAgeAll)
    }
  }

  /// The label of an auto-delete period.
  static func label(_ period: AutoDeletePeriod) -> String {
    switch period {
    case .off: L10n.string(.storageAutoDeleteOff)
    case .days30: L10n.string(.storageAge30Days)
    case .days90: L10n.string(.storageAge90Days)
    case .year1: L10n.string(.storageAge1Year)
    }
  }

  /// The sentence a finished action ends with.
  static func text(_ notice: StorageNotice) -> String {
    switch notice {
    case .mediaRemoved(let bytes):
      L10n.string(.storageResultMediaRemoved, formatShortFileSize(bytes))
    case .nothingToRemove: L10n.string(.storageResultNothingToRemove)
    case .chatCleared: L10n.string(.storageResultChatCleared)
    case .failed: L10n.string(.storageErrorGeneric)
    }
  }

  /// The body of the "Delete media" confirmation for `age`.
  static func mediaConfirmMessage(_ age: MediaAge) -> String {
    age == .all
      ? L10n.string(.storageConfirmMediaBodyAll)
      : L10n.string(.storageConfirmMediaBodyAge, label(age))
  }

  /// "12 messages" of a chat, from the plural of the message count.
  static func messageCount(_ count: Int) -> String {
    L10n.plural(.storageMessageCount, count: count)
  }
}

/// Tells the user how the action that just finished ended, once, and then clears `notice` from
/// the state.
private struct StorageNoticeModifier: ViewModifier {
  let notice: StorageNotice?
  let onShown: () -> Void

  @Environment(\.inAppNotifier) private var notifier

  func body(content: Content) -> some View {
    content.task(id: notice) {
      guard let notice else { return }
      notifier?.show(notice == .failed ? .error : .success, StorageCopy.text(notice))
      onShown()
    }
  }
}

extension View {
  func storageNotice(_ notice: StorageNotice?, onShown: @escaping () -> Void) -> some View {
    modifier(StorageNoticeModifier(notice: notice, onShown: onShown))
  }
}

extension ChatStorageUsage {
  /// The chat's name as the Storage screens show it: the note to self has none of its own, so it is
  /// named in the user's language.
  var shownName: String { type == .noteToSelf ? L10n.string(.noteToSelfTitle) : name }
}
