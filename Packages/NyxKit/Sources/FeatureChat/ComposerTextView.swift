import NyxDesignSystem
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The composer's text field: a `UITextView` that grows with its lines, as `TextField(axis:
/// .vertical)` did, which also takes a GIF, an animated WebP or a PNG that a keyboard or the
/// Paste menu hands over. A keyboard's GIFs go through the text view's paste configuration, so
/// nothing reads the pasteboard but a paste the person asked for.
struct ComposerTextView: UIViewRepresentable {
  @Binding var text: String
  let placeholder: String
  let placeholderColor: NyxColor
  let textColor: NyxColor
  let style: NyxTextStyle
  let disablesAutocorrection: Bool
  let isEnabled: Bool
  /// False while a voice note is recorded: the field keeps the keyboard up and takes nothing typed,
  /// since nobody would see it.
  var takesInput = true
  /// The recording strip stands where the field is: it is not drawn, nor read by VoiceOver. Done on
  /// the view itself, since SwiftUI takes the focus from a field it hides, and the keyboard with it.
  var isCovered = false
  /// An image the keyboard or the Paste menu handed over, with the extension of its type.
  let onPasteImage: @MainActor (Data, String) -> Void

  @NyxScale(relativeTo: .body) private var point

  func makeUIView(context: Context) -> PasteAwareTextView {
    let view = PasteAwareTextView()
    view.delegate = context.coordinator
    view.backgroundColor = .clear
    view.textContainerInset = .zero
    view.textContainer.lineFragmentPadding = 0
    view.isScrollEnabled = false
    view.setContentHuggingPriority(.defaultLow, for: .horizontal)
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    view.pasteConfiguration = PasteAwareTextView.configuration
    // The system features that read or learn what is typed stay off, at every setting of the app
    view.inlinePredictionType = .no
    if #available(iOS 18.0, *) { view.writingToolsBehavior = .none }
    view.addSubview(context.coordinator.placeholderLabel)
    context.coordinator.placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      context.coordinator.placeholderLabel.topAnchor.constraint(equalTo: view.topAnchor),
      context.coordinator.placeholderLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      context.coordinator.placeholderLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ])
    return view
  }

  func updateUIView(_ view: PasteAwareTextView, context: Context) {
    context.coordinator.parent = self
    view.onPasteImage = onPasteImage

    let size = style.fontSize * point
    let font = NyxFont.uiFont(for: style, size: size)
    let paragraph = Self.paragraph(
      of: text, lineSpacing: max(0, style.lineHeight * point - font.lineHeight))
    let attributes: [NSAttributedString.Key: Any] = [
      .font: font, .foregroundColor: textColor.uiColor, .paragraphStyle: paragraph,
      .kern: style.letterSpacing * point,
    ]
    view.typingAttributes = attributes
    if view.text != text && view.markedTextRange == nil {
      view.text = text
    }
    view.textStorage.setAttributes(
      attributes, range: NSRange(location: 0, length: view.textStorage.length))
    view.tintColor = textColor.uiColor
    view.isEditable = isEnabled
    view.alpha = isCovered ? 0 : 1
    view.accessibilityElementsHidden = isCovered
    view.autocorrectionType = disablesAutocorrection ? .no : .default
    view.spellCheckingType = disablesAutocorrection ? .no : .default
    view.accessibilityLabel = placeholder

    let label = context.coordinator.placeholderLabel
    label.attributedText = NSAttributedString(
      string: placeholder,
      attributes: attributes.merging([.foregroundColor: placeholderColor.uiColor]) { _, new in new }
    )
    label.isHidden = !view.text.isEmpty
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: PasteAwareTextView, context: Context)
    -> CGSize?
  {
    let width = proposal.width ?? 320
    let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    return CGSize(width: width, height: fitted.height)
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  /// The paragraph style of `text`: the app forces the direction of its language on every view, so
  /// the text sets its own.
  static func paragraph(of text: String, lineSpacing: CGFloat) -> NSParagraphStyle {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = lineSpacing
    let direction = writingDirection(of: text)
    paragraph.baseWritingDirection = direction
    paragraph.alignment = alignment(of: direction)
    return paragraph
  }

  /// The direction of the first letter of `text`, the way Unicode finds the direction of a
  /// paragraph (rules P2 and P3), or `.natural` while it has none: Arabic typed in an app in English
  /// runs right to left, as it does on Android, and English typed in an app in Arabic left to right.
  static func writingDirection(of text: String) -> NSWritingDirection {
    for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
      return rightToLeftScripts.contains { $0.contains(scalar.value) } ? .rightToLeft : .leftToRight
    }
    return .natural
  }

  /// The blocks of the scripts written right to left: Hebrew to Arabic Extended-A, their
  /// presentation forms, and the historic and African ones of the supplementary planes.
  private static let rightToLeftScripts: [ClosedRange<UInt32>] = [
    0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF,
  ]

  /// The side text in `direction` starts at; text with no letter yet follows the app.
  private static func alignment(of direction: NSWritingDirection) -> NSTextAlignment {
    switch direction {
    case .rightToLeft: .right
    case .leftToRight: .left
    default: .natural
    }
  }

  /// The edit menu without Look Up, Translate, Share, Replace and the like, which would hand the
  /// text to the system: the standard edit group (Cut, Copy, Paste, Select) stays, and so do the
  /// plain actions the system offers, such as a spelling suggestion.
  static func trimmed(_ suggested: [UIMenuElement]) -> UIMenu {
    UIMenu(
      children: suggested.filter { element in
        guard let menu = element as? UIMenu else { return true }
        return menu.identifier == .standardEdit
      })
  }

  @MainActor
  final class Coordinator: NSObject, UITextViewDelegate {
    var parent: ComposerTextView
    let placeholderLabel = UILabel()

    init(_ parent: ComposerTextView) {
      self.parent = parent
      placeholderLabel.numberOfLines = 0
      placeholderLabel.isUserInteractionEnabled = false
      placeholderLabel.isAccessibilityElement = false
    }

    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      ComposerTextView.trimmed(suggestedActions)
    }

    func textView(
      _ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String
    ) -> Bool {
      parent.takesInput
    }

    func textViewDidChange(_ textView: UITextView) {
      placeholderLabel.isHidden = !textView.text.isEmpty
      if parent.text != textView.text { parent.text = textView.text }
    }
  }
}

/// A `UITextView` whose paste configuration accepts a GIF, an animated WebP and a PNG next to text.
/// Those images are handed on instead of inserted; text is pasted as the text view does.
final class PasteAwareTextView: UITextView {
  static let imageTypes: [(type: UTType, pathExtension: String)] = [
    (.gif, "gif"), (.webP, "webp"), (.png, "png"),
  ]

  static let configuration = UIPasteConfiguration(
    acceptableTypeIdentifiers: [UTType.plainText, .utf8PlainText].map(\.identifier)
      + imageTypes.map { $0.type.identifier })

  var onPasteImage: (@MainActor (Data, String) -> Void)?

  override func paste(itemProviders: [NSItemProvider]) {
    for (type, pathExtension) in Self.imageTypes {
      guard
        let provider = itemProviders.first(where: {
          $0.hasItemConformingToTypeIdentifier(type.identifier)
        })
      else { continue }
      let handler = onPasteImage
      _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
        guard let data else { return }
        Task { @MainActor in handler?(data, pathExtension) }
      }
      return
    }
    super.paste(itemProviders: itemProviders)
  }
}
