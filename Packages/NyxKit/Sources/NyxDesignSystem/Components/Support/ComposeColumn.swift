import SwiftUI

/// The weight of a child of a `ComposeColumn`, as `Modifier.weight(w)` gives one in a Compose
/// `Column`; nil for a child without one.
private struct ComposeWeightKey: LayoutValueKey {
  static let defaultValue: Double? = nil
}

/// Whether a child of a `ComposeColumn` gives up height to the children after it.
private struct ComposeShrinksKey: LayoutValueKey {
  static let defaultValue = false
}

extension View {
  /// Has this child of a `ComposeColumn` measured in what the unweighted children after it leave
  /// at their smallest heights (what they measure at when given no height), so that this child,
  /// a scroll view, gives up height to them instead of pushing them off the bottom of the column.
  /// Compose has no such thing: its `Column` is safe because its text stops growing at 200%; a
  /// Dynamic Type size is not capped that way.
  public func composeShrinks() -> some View {
    layoutValue(key: ComposeShrinksKey.self, value: true)
  }

  /// Gives this child of a `ComposeColumn` a share of the height the unweighted children leave,
  /// in proportion to `weight`, as `Modifier.weight(weight)` does.
  public func composeWeight(_ weight: Double) -> some View {
    layoutValue(key: ComposeWeightKey.self, value: weight)
  }
}

/// Compose's `Column` measuring: the children without a weight are measured in order, each one
/// given the height the ones above it left, and the weighted children (`composeWeight(_:)`) share
/// what is then left.
///
/// A `VStack` gives each child its share of the height, so a child whose size depends on the room
/// it is given (the PIN keypad, which shrinks on a short screen) cannot tell how much room is
/// left; here it is told what the children before it left, as in Compose.
///
/// A child marked with `composeShrinks()` is measured in the room that is left less the smallest
/// heights of the unweighted children after it.
///
/// The children take the column's width, and sit at its leading edge when they are narrower.
///
/// A column that is offered no height (inside a scroll view) measures against `minHeight` when it
/// has one, and is at least that tall: it fills a viewport while its children fit, and grows past
/// it, for the scroll view to scroll, when they do not.
public struct ComposeColumn: Layout {
  let minHeight: CGFloat?

  public init(minHeight: CGFloat? = nil) {
    self.minHeight = minHeight
  }

  /// What each child takes, in order: the heights of the unweighted ones as they measure in the
  /// room that is left, and the weighted ones' shares of the rest.
  static func sizes(
    width: CGFloat?, height: CGFloat?, subviews: Subviews
  ) -> [CGSize] {
    var sizes = [CGSize](repeating: .zero, count: subviews.count)
    var remaining = height
    var totalWeight = 0.0
    for (index, subview) in subviews.enumerated() {
      if let weight = subview[ComposeWeightKey.self] {
        totalWeight += weight
        continue
      }
      var room = remaining
      if subview[ComposeShrinksKey.self], let left = remaining {
        var held: CGFloat = 0
        for later in (index + 1)..<subviews.count
        where subviews[later][ComposeWeightKey.self] == nil {
          held += subviews[later].sizeThatFits(ProposedViewSize(width: width, height: 0)).height
        }
        room = max(0, left - held)
      }
      let size = subview.sizeThatFits(ProposedViewSize(width: width, height: room))
      sizes[index] = size
      if let left = remaining { remaining = max(0, left - size.height) }
    }
    guard totalWeight > 0, let left = remaining else { return sizes }
    for (index, subview) in subviews.enumerated() {
      guard let weight = subview[ComposeWeightKey.self] else { continue }
      let share = left * weight / totalWeight
      let size = subview.sizeThatFits(ProposedViewSize(width: width, height: share))
      sizes[index] = CGSize(width: size.width, height: share)
    }
    return sizes
  }

  /// `proposal`'s dimension when it is a number to measure against, nil when the parent asks for
  /// the ideal size (nil) or for as much as there can be (infinity), where Compose's constraint is
  /// unbounded.
  private static func bounded(_ dimension: CGFloat?) -> CGFloat? {
    guard let dimension, dimension.isFinite else { return nil }
    return dimension
  }

  public func sizeThatFits(
    proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) -> CGSize {
    let width = Self.bounded(proposal.width)
    let height = Self.bounded(proposal.height) ?? minHeight
    let sizes = Self.sizes(width: width, height: height, subviews: subviews)
    let hasWeight = subviews.contains { $0[ComposeWeightKey.self] != nil }
    let content = sizes.reduce(0) { $0 + $1.height }
    return CGSize(
      width: width ?? sizes.map(\.width).max() ?? 0,
      height: hasWeight
        ? (minHeight == nil ? (height ?? content) : max(height ?? content, content)) : content
    )
  }

  public func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let sizes = Self.sizes(width: bounds.width, height: bounds.height, subviews: subviews)
    var y = bounds.minY
    for (subview, size) in zip(subviews, sizes) {
      subview.place(
        at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
        proposal: ProposedViewSize(width: bounds.width, height: size.height))
      y += size.height
    }
  }
}
