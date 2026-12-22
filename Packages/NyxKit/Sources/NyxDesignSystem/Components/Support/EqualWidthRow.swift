import SwiftUI

/// A row whose children take equal shares of its width, as a Compose `Row` of children that each
/// have `Modifier.weight(1f)`: whatever a child's own width would be, a long label does not widen
/// its share, and the share is the same for all of them. The children sit at the top, as a
/// `Row` with no `verticalAlignment` puts them; a call site whose Android row sets
/// `Alignment.CenterVertically` passes `.center`.
///
/// With `slots` above the number of children, each child keeps the share it would have among that
/// many, and the children sit in the middle of the row.
public struct EqualWidthRow: Layout {
  let spacing: CGFloat
  let verticalAlignment: VerticalAlignment
  let slots: Int

  public init(
    spacing: CGFloat = 0, verticalAlignment: VerticalAlignment = .top, slots: Int = 0
  ) {
    self.spacing = spacing
    self.verticalAlignment = verticalAlignment
    self.slots = slots
  }

  /// The width each of `count` children takes in a row `totalWidth` wide with `spacing` between
  /// them.
  public static func childWidth(totalWidth: CGFloat, count: Int, spacing: CGFloat) -> CGFloat {
    guard count > 0 else { return 0 }
    return max(0, totalWidth - spacing * CGFloat(count - 1)) / CGFloat(count)
  }

  public func sizeThatFits(
    proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) -> CGSize {
    guard !subviews.isEmpty else { return .zero }
    // With no width to share, the row is as wide as its widest child needs, for every child.
    let width =
      proposal.width
      ?? (subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0) * CGFloat(subviews.count)
      + spacing * CGFloat(subviews.count - 1)
    let share = Self.childWidth(
      totalWidth: width, count: max(slots, subviews.count), spacing: spacing)
    let height = subviews.map {
      $0.sizeThatFits(ProposedViewSize(width: share, height: proposal.height)).height
    }
    .max()
    return CGSize(width: width, height: height ?? 0)
  }

  public func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let share = Self.childWidth(
      totalWidth: bounds.width, count: max(slots, subviews.count), spacing: spacing)
    let used = share * CGFloat(subviews.count) + spacing * CGFloat(subviews.count - 1)
    var x = bounds.minX + (bounds.width - used) / 2
    for subview in subviews {
      let (y, anchor): (CGFloat, UnitPoint) =
        switch verticalAlignment {
        case .center: (bounds.midY, .leading)
        case .bottom: (bounds.maxY, .bottomLeading)
        default: (bounds.minY, .topLeading)
        }
      subview.place(
        at: CGPoint(x: x, y: y), anchor: anchor,
        proposal: ProposedViewSize(width: share, height: bounds.height))
      x += share + spacing
    }
  }
}
