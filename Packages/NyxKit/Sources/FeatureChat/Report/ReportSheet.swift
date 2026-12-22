import NyxDesignSystem
import NyxL10n
import SwiftUI

/// The report sheet of a chat: a reason, what happened, and a button that opens the mail app with
/// a message to `ReportMail.address` the person sends themselves. `name` is the contact or the
/// group; the switch to block as well is offered when `canBlock`, and `onBlock` runs once the
/// mail app has opened, or when none could, in which case the address is shown to copy.
struct ReportSheet: View {
  @Environment(\.nyxTheme) private var theme
  @Environment(\.openURL) private var openURL

  let name: String
  let canBlock: Bool
  let onBlock: () -> Void
  let onDismiss: () -> Void

  @State private var reason: ReportReason?
  @State private var text = ""
  @State private var alsoBlock = true
  @State private var noMail = false

  private static let fieldID = "reportText"

  var body: some View {
    BottomSheetModal(
      title: L10n.string(.chatReportTitle, name), onDismiss: onDismiss, liftedID: Self.fieldID
    ) {
      VStack(alignment: .leading, spacing: 0) {
        VStack(spacing: 0) {
          ForEach(ReportReason.allCases, id: \.self) { option in
            ChatTimerOption(
              label: L10n.string(option.labelKey), isSelected: option == reason,
              onClick: { reason = option })
          }
        }
        .accessibilityElement(children: .contain)

        GlassTextField(
          placeholder: L10n.string(.chatReportHint),
          text: Binding(get: { text }, set: { text = ReportMail.clamp($0) }),
          axis: .vertical, lineLimit: 8, minHeight: .ui(96), autocorrects: false,
          blocksKeyboards: true
        )
        .id(Self.fieldID)
        .padding(.horizontal, .ui(24))
        .padding(.vertical, .ui(12))

        if canBlock {
          SettingsToggleRow(
            label: L10n.string(.chatReportAlsoBlock, name), checked: alsoBlock,
            onCheckedChange: { alsoBlock = $0 },
            onToggleLabel: L10n.string(.chatReportAlsoBlock, name),
            toggleStateDescription: L10n.string(
              alsoBlock ? .chatReportStateOn : .chatReportStateOff))
        }

        Text(L10n.string(.chatReportNote))
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(theme.colors.contentSecondary)
          .padding(.horizontal, .ui(24))
          .padding(.vertical, .ui(8))

        if noMail {
          Text(L10n.string(.chatReportNoMail))
            .nyxTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(theme.colors.content)
            .padding(.horizontal, .ui(24))
            .padding(.vertical, .ui(8))
          ModalCancelButton(L10n.string(.chatReportCopy)) {
            SensitivePasteboard.copy(ReportMail.address)
          }
          .padding(.horizontal, .ui(24))
        }
      }
    } bottom: {
      ModalButtons(
        primary: L10n.string(.chatReportSend), enabled: reason != nil && !noMail, onPrimary: send,
        cancel: L10n.string(.buttonCancel), onCancel: onDismiss
      )
      .padding(.horizontal, .ui(24))
      .padding(.top, NyxDimensions.sectionGap)
      .padding(.bottom, .ui(40))
    }
  }

  private func send() {
    guard let reason, let url = URL(string: ReportMail.link(reason: reason, text: text)) else {
      return
    }
    let block = canBlock && alsoBlock
    openURL(url) { accepted in
      if block { onBlock() }
      if accepted { onDismiss() } else { noMail = true }
    }
  }
}
