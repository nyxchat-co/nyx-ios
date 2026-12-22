import NyxDesignSystem
import NyxL10n
import SwiftUI
import UIKit

/// The full text of one message in a sheet, where a part of it can be picked with the system
/// handles: the bubbles themselves stay unselectable so a long press keeps starting the message
/// selection.
struct SelectTextSheet: View {
  let text: String
  let onDismiss: () -> Void

  var body: some View {
    BottomSheetModal(title: L10n.string(.selectTextSheetTitle), onDismiss: onDismiss) {
      SelectableText(text: text)
        .padding(.horizontal, .ui(8))
    }
  }
}

/// A read-only text view whose selection Copy puts on the pasteboard through
/// `SensitivePasteboard`, as the Copy action does, so a part of a message is as local and as
/// short-lived as the whole of it.
private struct SelectableText: UIViewRepresentable {
  @Environment(\.nyxTheme) private var theme
  let text: String

  func makeUIView(context: Context) -> UITextView {
    let view = CopyingTextView()
    view.isEditable = false
    view.isScrollEnabled = false
    view.backgroundColor = .clear
    view.textContainerInset = .zero
    view.textContainer.lineFragmentPadding = 0
    view.adjustsFontForContentSizeCategory = true
    return view
  }

  func updateUIView(_ view: UITextView, context: Context) {
    view.text = text
    view.font = NyxFont.scaledUIFont(for: NyxTypography.bodyLarge)
    view.textColor = UIColor(theme.colors.content.color)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
    let width = proposal.width ?? UIScreen.main.bounds.width
    return uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
  }
}

private final class CopyingTextView: UITextView {
  override func copy(_ sender: Any?) {
    guard let range = selectedTextRange, let picked = text(in: range) else { return }
    SensitivePasteboard.copy(picked)
  }

  /// Only Copy and Select All: Share, Look Up and Translate would hand the text to the system.
  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    action == #selector(copy(_:)) || action == #selector(selectAll(_:))
  }
}
