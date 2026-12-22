import SwiftUI

/// A screen's column that fills the room it is given and scrolls when its content is taller (a
/// phone turned sideways, a large text size). A `Spacer` that pushes the last part to the bottom
/// still takes the free room while everything fits, since the column is never shorter than the
/// room. It runs at most `NyxDimensions.contentMaxWidth` wide, centred; the background, the
/// insets and the padding go around it.
public struct ScrollingScreenColumn<Content: View>: View {
  let alignment: HorizontalAlignment
  let liftedID: AnyHashable?
  let content: Content

  /// `liftedID` names a view of the content, a field, that is scrolled clear of what floats over
  /// the column's bottom once the keyboard is up.
  public init(
    alignment: HorizontalAlignment = .leading, liftedID: AnyHashable? = nil,
    @ViewBuilder content: () -> Content
  ) {
    self.alignment = alignment
    self.liftedID = liftedID
    self.content = content()
  }

  public var body: some View {
    GeometryReader { viewport in
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: alignment, spacing: 0) { content }
            .frame(maxWidth: NyxDimensions.contentMaxWidth)
            .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onReceive(
          NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)
        ) { _ in
          guard let liftedID else { return }
          withAnimation { proxy.scrollTo(liftedID, anchor: .bottom) }
        }
      }
    }
  }
}
