import SwiftUI

/// A column that is as tall as its content while the room allows and scrolls when it does not, as
/// a Compose `Column` with `Modifier.weight(1f, fill = false).verticalScroll(...)` does: a sheet
/// with the keyboard up keeps its buttons at their height and scrolls the part above them.
///
/// A `ScrollView` alone takes all the height it is offered, which would stretch the sheet over the
/// screen; this one is held to the height its content measured.
public struct ShrinkingScroll<Content: View>: View {
  let content: Content
  /// The most it grows to before it scrolls; nil lets it grow as far as the room allows. A frame
  /// around it would take the whole cap even for a short list, centring the content in a gap.
  let maxHeight: CGFloat?

  /// The content's height, once it is measured; until then the scroll view is not held.
  @State private var contentHeight: CGFloat?

  public init(maxHeight: CGFloat? = nil, @ViewBuilder content: () -> Content) {
    self.maxHeight = maxHeight
    self.content = content()
  }

  public var body: some View {
    ScrollView {
      content
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(maxHeight: contentHeight.map { height in maxHeight.map { min($0, height) } ?? height })
    .modifier(HiddenScrollEdgeEffect())
  }
}

private struct HiddenScrollEdgeEffect: ViewModifier {
  func body(content: Content) -> some View {
    if #available(iOS 26, *) {
      content.scrollEdgeEffectHidden(true, for: .all)
    } else {
      content
    }
  }
}
