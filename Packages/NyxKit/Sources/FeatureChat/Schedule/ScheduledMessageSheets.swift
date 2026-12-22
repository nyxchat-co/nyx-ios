import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import SwiftUI

/// The sheets of the scheduled send on the chat screen, drawn from `ChatUiState.scheduleSheet`:
/// the time of the draft in the composer, and the menu of a scheduled message with its text and
/// time. A sheet whose message is no longer scheduled (it was sent, or deleted, while the sheet was
/// open) closes itself.
struct ScheduledSendHost: View {
  let state: ChatUiState
  let viewModel: ChatViewModel

  var body: some View {
    switch state.scheduleSheet {
    case nil:
      EmptyView()
    case .draft:
      ScheduleTimeSheet(
        onPick: { at in
          viewModel.onScheduleSheetDismissed()
          viewModel.scheduleDraft(at: at)
        },
        onDismiss: viewModel.onScheduleSheetDismissed)
    case .menu(let id), .editText(let id), .changeTime(let id):
      if let message = state.scheduledMessage(id), let at = message.scheduledAt {
        sheet(for: message, at: at)
      } else {
        Color.clear.onAppear(perform: viewModel.onScheduleSheetDismissed)
      }
    }
  }

  @ViewBuilder
  private func sheet(for message: Message, at: Int64) -> some View {
    let id = message.id
    switch state.scheduleSheet {
    case .editText:
      ScheduledTextSheet(
        initial: message.content, hasAttachments: !message.attachments.isEmpty,
        onSave: { viewModel.saveScheduledText(id, text: $0) },
        onDismiss: viewModel.onScheduleSheetDismissed)
    case .changeTime:
      ScheduleTimeSheet(
        onPick: { viewModel.changeScheduledTime(id, at: $0) },
        onDismiss: viewModel.onScheduleSheetDismissed)
    default:
      ScheduledMessageMenu(
        at: at,
        // A view-once message takes no caption, so there is no text to edit
        canEditText: !message.viewOnce,
        onEditText: { viewModel.onScheduledTextRequested(id) },
        onChangeTime: { viewModel.onScheduledTimeRequested(id) },
        onSendNow: { viewModel.sendScheduledNow(id) },
        onDelete: { viewModel.deleteScheduled(id) },
        onDismiss: viewModel.onScheduleSheetDismissed)
    }
  }
}

/// The four things a scheduled message can be given: its text, its time, its send now, its end.
struct ScheduledMessageMenu: View {
  @Environment(\.nyxTheme) private var theme
  let at: Int64
  let canEditText: Bool
  let onEditText: () -> Void
  let onChangeTime: () -> Void
  let onSendNow: () -> Void
  let onDelete: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    BottomSheetModal(title: L10n.string(.scheduleMenuTitle), onDismiss: onDismiss) {
      VStack(alignment: .leading, spacing: 0) {
        Text(ScheduledMoment.of(at, now: SystemClock().currentTimeMillis).sendsAtText)
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(theme.colors.contentSecondary)
          .padding(.horizontal, .ui(20))
          .padding(.bottom, NyxDimensions.textGap)
        VStack(spacing: 0) {
          if canEditText {
            ChatMenuItem(
              label: L10n.string(.scheduleMenuEdit), icon: .pencil, action: onEditText)
          }
          ChatMenuItem(
            label: L10n.string(.scheduleMenuChangeTime), icon: .clock, action: onChangeTime)
          ChatMenuItem(label: L10n.string(.scheduleMenuSendNow), icon: .send, action: onSendNow)
          ChatMenuItem(label: L10n.string(.chatMenuActionDelete), icon: .trash, action: onDelete)
        }
        .padding(.horizontal, NyxDimensions.paddingSmall)
      }
    }
  }
}

/// The text of a scheduled message, to change before it goes. A message with attachments may end
/// up with an empty caption.
struct ScheduledTextSheet: View {
  @Environment(\.nyxTheme) private var theme
  let initial: String
  let hasAttachments: Bool
  let onSave: (String) -> Void
  let onDismiss: () -> Void

  @State private var text: String

  init(
    initial: String, hasAttachments: Bool, onSave: @escaping (String) -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.initial = initial
    self.hasAttachments = hasAttachments
    self.onSave = onSave
    self.onDismiss = onDismiss
    _text = State(initialValue: initial)
  }

  var body: some View {
    BottomSheetModal(title: L10n.string(.scheduleEditTitle), onDismiss: onDismiss) {
      VStack(spacing: 0) {
        GlassTextField(
          placeholder: L10n.string(.chatMessagePlaceholder), text: $text,
          label: L10n.string(.scheduleEditTitle), axis: .vertical, lineLimit: 6
        )
        .padding(.horizontal, .ui(24))
        ScheduleSheetButtons(
          confirm: L10n.string(.scheduleEditSave),
          enabled: hasAttachments || MessageText.hasText(KotlinText.trim(text)),
          onBack: onDismiss, onConfirm: { onSave(text) }
        )
        .padding(.top, NyxDimensions.spacingSmall)
      }
    }
  }
}
