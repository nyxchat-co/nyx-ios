import NyxDesignSystem
import Observation
import SwiftUI

/// What the floating date pill shows and whether it shows: the day of the topmost message the list
/// reports, and `FloatingDateController`'s answer to whether the user is scrolling.
///
/// An observable of its own, so a scroll sample redraws the pill and not the chat's rows.
@MainActor
@Observable
final class FloatingDatePillState {
  /// The label the pill says; held after the list leaves the dated rows, so the pill fades out with
  /// its last text.
  private(set) var date: FloatingDate?
  private(set) var isVisible = false

  /// The rows the list draws, newest first, which the topmost one is looked up in.
  @ObservationIgnored var rows: [ChatRow] = []
  @ObservationIgnored let controller: FloatingDateController
  @ObservationIgnored private let now: () -> Int64

  init(
    controller: FloatingDateController = FloatingDateController(),
    now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
  ) {
    self.controller = controller
    self.now = now
    controller.onVisibility = { [weak self] visible in self?.isVisible = visible }
  }

  /// The list reports the rows on screen: the pill reads the day of the topmost one.
  func sampled(_ range: ChatListWindowing.VisibleRange?) {
    guard let range,
      let timestamp = topmostDateTimestamp(rows: rows, visibleIndices: [range.first, range.last])
    else { return }
    let label = floatingDateLabel(timestamp: timestamp, now: now())
    if label != date { date = label }
  }
}

/// The date of the topmost message, in a pill at the top of the list while it scrolls. It fades in
/// with the scroll and out after it (`FloatingDateController`); the date separators in the list stay.
/// A screen reader skips it: the separator says the same where it is: nyx-android's
/// `FloatingDatePill`.
struct FloatingDatePill: View {
  /// 120 ms in, 300 ms out.
  static let fadeIn = Animation.easeIn(duration: 0.12)
  static let fadeOut = Animation.easeOut(duration: 0.3)

  let state: FloatingDatePillState

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let shown = state.isVisible && state.date != nil
    let onSurface = theme.colorScheme.onSurface
    Text(state.date?.label ?? "")
      .nyxTextStyle(NyxTypography.bodySmall)
      .foregroundStyle(onSurface)
      .padding(.horizontal, NyxDimensions.spacingSmall + NyxDimensions.spacingXSmall)
      .padding(.vertical, NyxDimensions.spacingXSmall)
      .glassFill(in: Capsule())
      .opacity(shown ? 1 : 0)
      .animation(shown ? Self.fadeIn : Self.fadeOut, value: shown)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}
