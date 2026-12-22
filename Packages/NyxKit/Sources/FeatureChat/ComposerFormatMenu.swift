import NyxL10n
import ObjectiveC
import SwiftUI
import UIKit

/// Adds Bold, Italic, Strikethrough and Monospace to the text-selection menu of the composer's
/// text view, each wrapping the selection in its `TextFormatting` markers. SwiftUI owns the text
/// view's delegate, so this puts a delegate in front of it that answers the menu and forwards
/// everything else.
struct FormatMenuHook: UIViewRepresentable {
  func makeUIView(context: Context) -> HookView { HookView() }

  func updateUIView(_ view: HookView, context: Context) { view.install() }

  static func dismantleUIView(_ view: HookView, coordinator: ()) { view.uninstall() }

  final class HookView: UIView {
    private weak var installedIn: UITextView?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      install()
    }

    /// Puts the menu delegate in front of the text view's own. The delegate lives as long as the
    /// text view does; a text view whose own delegate is not there yet is left for the next try.
    func install() {
      guard let textView = PasteImageHook.HookView.textView(near: self),
        let current = textView.delegate
      else { return }
      let menuDelegate =
        objc_getAssociatedObject(textView, &FormatMenuDelegate.key) as? FormatMenuDelegate
        ?? FormatMenuDelegate()
      guard current !== menuDelegate else { return }
      menuDelegate.original = current
      objc_setAssociatedObject(
        textView, &FormatMenuDelegate.key, menuDelegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
      textView.delegate = menuDelegate
      installedIn = textView
    }

    func uninstall() {
      guard let textView = installedIn,
        let menuDelegate = textView.delegate as? FormatMenuDelegate
      else { return }
      textView.delegate = menuDelegate.original
    }
  }

  final class FormatMenuDelegate: NSObject, UITextViewDelegate {
    nonisolated(unsafe) static var key: UInt8 = 0
    weak var original: UITextViewDelegate?

    override func responds(to selector: Selector!) -> Bool {
      super.responds(to: selector) || original?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
      original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
    }

    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange,
      suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      let suggested =
        original?.textView?(
          textView, editMenuForTextIn: range, suggestedActions: suggestedActions)
        ?? UIMenu(children: suggestedActions)
      guard range.length > 0 else { return suggested }
      let formats: [(L10nKey, String)] = [
        (.formatBold, "*"), (.formatItalic, "_"), (.formatStrikethrough, "~"),
        (.formatMonospace, "`"),
      ]
      let actions = formats.map { title, marker in
        UIAction(title: L10n.string(title)) { _ in Self.wrap(textView, in: marker) }
      }
      return UIMenu(
        children: suggested.children + [UIMenu(options: .displayInline, children: actions)])
    }

    /// The selection of `textView` inside `marker`, outside its leading and trailing whitespace,
    /// and still selected. A selection over a line break takes the block's marker, as the
    /// single backtick does not cross one.
    private static func wrap(_ textView: UITextView, in marker: String) {
      let selection = textView.selectedRange
      let text = (textView.text ?? "") as NSString
      let selected = text.substring(with: selection)
      let trimmed = selected.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, let leading = selected.range(of: trimmed) else { return }
      let inner = NSRange(
        location: selection.location + selected[..<leading.lowerBound].utf16.count,
        length: trimmed.utf16.count)
      let fence = marker == "`" && trimmed.contains("\n") ? "```" : marker
      guard
        let start = textView.position(from: textView.beginningOfDocument, offset: inner.location),
        let end = textView.position(from: start, offset: inner.length),
        let target = textView.textRange(from: start, to: end)
      else { return }
      textView.replace(target, withText: fence + trimmed + fence)
      textView.selectedRange = NSRange(
        location: inner.location + fence.utf16.count, length: inner.length)
    }
  }
}
