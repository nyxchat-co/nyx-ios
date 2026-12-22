import SwiftUI

/// The bottom action of a screen, where every screen with a main button puts it: full width with
/// the `bottomActionHorizontal` side margins and `bottomActionBottom` above the home indicator.
///
/// Attach it with `bottomActionBar { }`: that is a `safeAreaInset` on the bottom edge, so the bar
/// rides the keyboard with its animation, the content above it shrinks instead of the button
/// jumping between two margins, and with the keyboard closed the bar is back at the same spot.
/// Put the primary `GlassButton` inside with `fillsWidth: true` and `size: .large`.
public struct BottomActionBar<Content: View>: View {
  let content: Content

  public init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  public var body: some View {
    VStack(spacing: .ui(20)) { content }
      .bottomAction()
  }
}

extension View {
  /// Where a lone bottom button sits, with no bar around it: full width inside the
  /// `bottomActionHorizontal` side margins, `sectionGap` above and `bottomActionBottom` below. A
  /// `BottomActionBar` only stacks several items at this spot.
  public func bottomAction() -> some View {
    frame(maxWidth: NyxDimensions.contentMaxWidth)
      .padding(.horizontal, NyxDimensions.bottomActionHorizontal)
      .padding(.top, NyxDimensions.sectionGap)
      .padding(.bottom, NyxDimensions.bottomActionBottom)
      .frame(maxWidth: .infinity)
  }

  /// Floats the lone button over this view, placed by `bottomAction()`, with no container or
  /// background behind it. The scroll views inside run under the button down to the keyboard or
  /// the screen's bottom, and end in empty space as tall as the button with its margins, the
  /// keyboard left out. With `isVisible` false the button is gone and the space with it.
  public func floatingBottomAction<Button: View>(
    isVisible: Bool = true, @ViewBuilder button: () -> Button
  ) -> some View {
    modifier(FloatingBottomAction(isVisible: isVisible, button: button()))
  }

  /// Pins `content` to the bottom of the screen as a `BottomActionBar`; with `isVisible` false
  /// the bar is gone and takes no room.
  public func bottomActionBar<Content: View>(
    isVisible: Bool = true, @ViewBuilder content: () -> Content
  ) -> some View {
    safeAreaInset(edge: .bottom, spacing: 0) {
      if isVisible { BottomActionBar(content: content) }
    }
  }
}

private struct FloatingBottomAction<Button: View>: ViewModifier {
  let isVisible: Bool
  let button: Button
  @State private var areaHeight: CGFloat = 0

  func body(content: Content) -> some View {
    content
      .contentMargins(.bottom, isVisible ? areaHeight : 0, for: .scrollContent)
      .overlay(alignment: .bottom) {
        if isVisible {
          button
            // Over a tall keyboard two buttons may not fit: they keep their height
            .fixedSize(horizontal: false, vertical: true)
            .bottomAction()
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { areaHeight = $0 }
        }
      }
  }
}
