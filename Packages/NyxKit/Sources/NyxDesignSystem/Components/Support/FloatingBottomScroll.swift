import SwiftUI

/// A sheet's scrolling content with its buttons floating over the bottom, no container behind
/// them: the content scrolls under the buttons, ends in space as tall as they are, and `liftedID`,
/// a view of the content, is scrolled clear of them once the keyboard is up. Like
/// `ShrinkingScroll`, it is only as tall as the content, and scrolls when the room runs out.
public struct FloatingBottomScroll<Content: View, Bottom: View>: View {
  let liftedID: AnyHashable?
  let maxHeight: CGFloat?
  let content: Content
  let bottom: Bottom
  @State private var bottomHeight: CGFloat = 0

  public init(
    liftedID: AnyHashable? = nil, maxHeight: CGFloat? = nil, @ViewBuilder content: () -> Content,
    @ViewBuilder bottom: () -> Bottom
  ) {
    self.liftedID = liftedID
    self.maxHeight = maxHeight
    self.content = content()
    self.bottom = bottom()
  }

  public var body: some View {
    ScrollViewReader { proxy in
      ShrinkingScroll(maxHeight: maxHeight) {
        VStack(spacing: 0) {
          content.frame(maxWidth: .infinity, alignment: .leading)
          Color.clear.frame(height: bottomHeight)
        }
      }
      .overlay(alignment: .bottom) {
        bottom.onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { bottomHeight = $0 }
      }
      .onReceive(
        NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)
      ) { _ in
        guard let liftedID else { return }
        withAnimation { proxy.scrollTo(liftedID, anchor: .bottom) }
      }
    }
  }
}
