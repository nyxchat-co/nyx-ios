import NyxDesignSystem
import NyxL10n
import SwiftUI

/// The sheet of a verification link opened from outside Nyx, over whatever the user is on: nyx-android's
/// `VerifyLinkHost`. It stays: any page can fire the link, so the user is asked before anything is
/// verified, and told to go on only if the contact sent it outside Nyx.
public struct VerifyLinkSheet: View {
  let viewModel: VerifyLinkViewModel

  @Environment(\.nyxTheme) private var theme

  public init(viewModel: VerifyLinkViewModel) {
    self.viewModel = viewModel
  }

  public var body: some View {
    Group {
      switch viewModel.state {
      case .idle:
        EmptyView()
      case .confirm(let conversationId, let contactName):
        sheet(
          title: L10n.string(.verifyLinkTitle, contactName),
          text: L10n.string(.verifyLinkBody), primary: L10n.string(.verifyLinkConfirm),
          onPrimary: { viewModel.onConfirmed(conversationId) }, cancellable: true)
      case .own:
        sheet(
          title: "", text: L10n.string(.verifyLinkOwn), primary: L10n.string(.verifyLinkOk),
          onPrimary: { viewModel.onDismissed() }, cancellable: false)
      case .noMatch:
        sheet(
          title: "", text: L10n.string(.verifyLinkNoMatch), primary: L10n.string(.verifyLinkOk),
          onPrimary: { viewModel.onDismissed() }, cancellable: false)
      }
    }
    .task { await viewModel.observe() }
  }

  private func sheet(
    title: String, text: String, primary: String, onPrimary: @escaping () -> Void,
    cancellable: Bool
  ) -> some View {
    BottomSheetModal(title: title, onDismiss: viewModel.onDismissed) {
      VStack(alignment: .leading, spacing: NyxDimensions.sectionGap) {
        Text(text)
          .nyxTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(theme.colors.content)
        if cancellable {
          ModalButtons(
            primary: primary, onPrimary: onPrimary, cancel: L10n.string(.buttonCancel),
            onCancel: { viewModel.onDismissed() })
        } else {
          GlassButton(
            primary, size: .medium, fillsWidth: true, icon: nil, fitsOneLine: true,
            action: onPrimary)
        }
      }
      .padding(.horizontal, .ui(8))
    }
  }
}
