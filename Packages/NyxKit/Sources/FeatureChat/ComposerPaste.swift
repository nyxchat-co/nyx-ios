import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// An image taken from the clipboard or a keyboard: its bytes and the extension its own format
/// names, which the pick staging reads the kind from.
public struct PastedImage: Sendable {
  let data: Data
  let fileExtension: String

  init(data: Data) {
    self.data = data
    fileExtension =
      CGImageSourceCreateWithData(data as CFData, nil)
      .flatMap(CGImageSourceGetType)
      .flatMap { UTType($0 as String) }?.preferredFilenameExtension ?? "png"
  }
}

/// Lets the composer's text view take a pasted image. SwiftUI's field has no paste hook on iOS, so
/// this finds the text view behind it and gives it a paste configuration that accepts images and a
/// paste delegate that hands them over, leaving every text paste to the text view.
struct PasteImageHook: UIViewRepresentable {
  let onPaste: (PastedImage) -> Void

  func makeUIView(context: Context) -> HookView { HookView() }

  func updateUIView(_ view: HookView, context: Context) {
    view.pasteDelegate.onPaste = onPaste
    view.install()
  }

  final class HookView: UIView {
    let pasteDelegate = ImagePasteDelegate()

    override func didMoveToWindow() {
      super.didMoveToWindow()
      install()
    }

    func install() {
      guard let textView = Self.textView(near: self), textView.pasteDelegate !== pasteDelegate
      else { return }
      textView.pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [
        UTType.image.identifier, UTType.text.identifier,
      ])
      textView.pasteDelegate = pasteDelegate
    }

    /// The text view of the field this view is the background of: the first one under the nearest
    /// ancestor that holds one whose frame contains this view's, a point of slack apart.
    static func textView(near view: UIView) -> UITextView? {
      let frame = view.convert(view.bounds, to: nil).insetBy(dx: 1, dy: 1)
      var ancestor = view.superview
      while let current = ancestor {
        if let found = firstTextView(in: current, containing: frame) { return found }
        ancestor = current.superview
      }
      return nil
    }

    private static func firstTextView(in view: UIView, containing frame: CGRect) -> UITextView? {
      if let textView = view as? UITextView,
        textView.convert(textView.bounds, to: nil).contains(frame)
      {
        return textView
      }
      for subview in view.subviews {
        if let found = firstTextView(in: subview, containing: frame) { return found }
      }
      return nil
    }
  }

  final class ImagePasteDelegate: NSObject, UITextPasteDelegate {
    var onPaste: (PastedImage) -> Void = { _ in }

    func textPasteConfigurationSupporting(
      _ textPasteConfigurationSupporting: any UITextPasteConfigurationSupporting,
      transform item: UITextPasteItem
    ) {
      let provider = item.itemProvider
      guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
        item.setDefaultResult()
        return
      }
      if provider.hasItemConformingToTypeIdentifier(UTType.text.identifier) {
        item.setDefaultResult()
      } else {
        item.setNoResult()
      }
      _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) {
        [weak self] data, _ in
        guard let data else { return }
        Task { @MainActor in self?.onPaste(PastedImage(data: data)) }
      }
    }
  }
}
