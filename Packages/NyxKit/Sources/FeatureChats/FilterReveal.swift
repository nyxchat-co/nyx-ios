import NyxDesignSystem
import SwiftUI

/// A list with its filter row above the first item, scrolled out of sight until the list is pulled
/// down.
///
/// The row is part of what scrolls, so it follows the finger and nothing is laid out again under a
/// drag. `FilterRowRest` brings it to rest fully open or fully hidden.
struct FilterRevealList<Filters: View, Content: View>: View {
  @Environment(\.nyxTheme) private var theme
  /// Whether the row stays in sight, over the list when that is scrolled.
  let isPinned: Bool
  @ViewBuilder let filters: Filters
  @ViewBuilder let content: Content

  /// The tab's header, which lies over this list where there is one.
  private let header = TabHeaderTopSpace()
  @State private var rowHeight: CGFloat = 0

  private enum Part: Hashable { case row, list }

  var body: some View {
    let collapse = header.collapse
    GeometryReader { container in
      ScrollViewReader { scroll in
        ScrollView(.vertical) {
          VStack(spacing: 0) {
            VStack(spacing: 0) { filters }
              .frame(maxWidth: .infinity)
              // A point higher than the row, so no seam shows under the header it is pinned to
              .background(theme.colors.background.color.padding(.top, -1))
              .onGeometryChange(for: CGFloat.self, of: \.size.height) { rowHeight = $0 }
              .visualEffect { [isPinned] row, geometry in
                row.offset(
                  y: isPinned ? max(0, -geometry.frame(in: .scrollView).minY - collapse) : 0)
              }
              .zIndex(1)
              .id(Part.row)
            // As tall as the screen at least, or a short list could not scroll the row away; with
            // the row pinned there is nothing to scroll away, and the row takes its share
            content
              .frame(
                maxWidth: .infinity,
                minHeight: max(0, container.size.height - header.top - (isPinned ? rowHeight : 0)),
                alignment: .top
              )
              .id(Part.list)
          }
          .reportsTabScroll(lead: isPinned ? 0 : rowHeight)
        }
        .underTabHeader()
        .scrollTargetBehavior(FilterRowRest(rowHeight: rowHeight, isPinned: isPinned))
        .onAppear { scroll.scrollTo(isPinned ? Part.row : .list, anchor: .top) }
        .onChange(of: rowHeight) {
          if !isPinned { scroll.scrollTo(Part.list, anchor: .top) }
        }
        // Another filter is another list, read from its top
        .onChange(of: isPinned) { scroll.scrollTo(Part.row, anchor: .top) }
      }
    }
  }
}

/// Where a list with a filter row above it comes to rest: never with a part of the row in sight.
struct FilterRowRest: ScrollTargetBehavior {
  let rowHeight: CGFloat
  let isPinned: Bool

  func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
    guard !isPinned else { return }
    target.rect.origin.y = offset(
      proposed: target.rect.minY, start: context.originalTarget.rect.minY,
      isFling: context.velocity.dy != 0)
  }

  /// The offset to rest at for a drag that began at `start` and would end at `proposed`. A fling
  /// that runs the list up to its top leaves the row hidden: only a pull opens it.
  func offset(proposed: CGFloat, start: CGFloat, isFling: Bool) -> CGFloat {
    if proposed >= rowHeight { return proposed }
    if isFling && start > rowHeight + 1 { return rowHeight }
    return proposed < rowHeight / 2 ? 0 : rowHeight
  }
}
