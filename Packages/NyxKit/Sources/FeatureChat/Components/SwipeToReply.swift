import NyxDesignSystem
import NyxL10n
import SwiftUI
import UIKit

/// What the swipe uses, with Android's values.
enum SwipeToReplyDefaults {
  /// How far the content follows the finger.
  static let maxDrag: CGFloat = 72

  /// Letting go past this replies.
  static let threshold: CGFloat = 56

  /// The arrow's side.
  static let arrowSize: CGFloat = .ui(24)

  /// How far a finger travels before a drag starts: the touch slop of Android's `ViewConfiguration`.
  static let slop: CGFloat = 8
}

/// The drag of a swipe to reply, apart from the view so it can be driven touch by touch: the
/// pointer loop of nyx-android's `swipeToReply`.
///
/// A drag starts once the finger has travelled `SwipeToReplyDefaults.slop`; when it went more
/// across than along it is a swipe, and otherwise the whole touch is left to the list's scroll.
/// The distance it moved before that counts for nothing, as Android consumes the move that crosses
/// the slop without applying it. From then on the content follows the finger towards the end of
/// the line, up to `maxDrag`; moving back past where the drag began leaves it at 0. Letting go
/// past `threshold` replies, and passing it gives one tick (`Event.armed`).
///
/// A child that keeps its own horizontal drag (a voice note's track, an album's pager) claims the
/// touch while its finger is down (`claim()`, `release()`): a claimed touch is no swipe, as
/// Android's `swipeToReply` gives up on a move a child has consumed.
struct SwipeToReplyDrag: Equatable {
  enum Event: Equatable {
    /// The drag went past the threshold: the haptic.
    case armed
    /// The finger lifted past the threshold.
    case reply
  }

  /// How far the content has moved along the reply direction, 0 to `maxDrag`.
  private(set) var offset: CGFloat = 0

  /// Whether the touch is a swipe that is under way.
  private(set) var isSwiping = false

  /// The touch is a vertical one, left to the list for good.
  private var isLeftToTheList = false
  /// A child holds the touch for its own drag, from its first move to its lift.
  private var isClaimed = false
  private var isArmed = false
  /// The finger's travel along the reply direction at the last move.
  private var lastTravel: CGFloat = 0
  /// The touch has ended, by a lift or by the system taking it.
  private var isFinished = false

  /// The finger is at `translation` from where it went down. `layoutDirection` tells which way
  /// the end of the line is.
  mutating func changed(translation: CGSize, layoutDirection: LayoutDirection) -> [Event] {
    // A move after a touch has ended is the next touch
    if isFinished { began() }
    guard !isLeftToTheList, !isClaimed else { return [] }
    let travel = translation.width * (layoutDirection == .rightToLeft ? -1 : 1)
    if !isSwiping {
      guard max(abs(translation.width), abs(translation.height)) >= SwipeToReplyDefaults.slop else {
        return []
      }
      guard abs(translation.width) >= abs(translation.height) else {
        isLeftToTheList = true
        return []
      }
      isSwiping = true
      lastTravel = travel
      return []
    }
    offset = min(max(offset + travel - lastTravel, 0), SwipeToReplyDefaults.maxDrag)
    lastTravel = travel
    let past = offset >= SwipeToReplyDefaults.threshold
    defer { isArmed = past }
    return past && !isArmed ? [.armed] : []
  }

  /// Whether a pan is a swipe to reply: more across than along and towards the end of the line.
  /// UIKit asks as the pan begins, when the finger may have moved less than the slop, so the
  /// velocity decides until the translation has passed it.
  static func shouldBegin(
    translation: CGSize, velocity: CGSize = .zero, layoutDirection: LayoutDirection
  ) -> Bool {
    let sign: CGFloat = layoutDirection == .rightToLeft ? -1 : 1
    let moved = max(abs(translation.width), abs(translation.height)) >= SwipeToReplyDefaults.slop
    let vector = moved ? translation : velocity
    return vector.width * sign > 0 && abs(vector.width) > abs(vector.height)
  }

  /// A child took the touch for its own drag: this row does not swipe until `release()`. It
  /// comes with the child's first move, ahead of the slop this drag waits for.
  mutating func claim() {
    isClaimed = true
  }

  /// The child's touch ended, by a lift or by the system taking it.
  mutating func release() {
    isClaimed = false
  }

  /// The finger lifted: the reply, when the drag is past the threshold. The content springs back
  /// either way, which the view does by `reset()`.
  mutating func ended() -> [Event] {
    guard !isFinished else { return [] }
    isFinished = true
    isClaimed = false
    return isSwiping && isArmed ? [.reply] : []
  }

  /// The system took the touch away (a call, an alert, the row leaving the screen): a gesture the
  /// system cancelled replies to nothing.
  mutating func cancelled() {
    isFinished = true
    isClaimed = false
    isArmed = false
  }

  /// A new touch: the drag starts over from where the content stands.
  private mutating func began() {
    isSwiping = false
    isLeftToTheList = false
    isArmed = false
    isFinished = false
    lastTravel = 0
  }

  /// The content is back at rest.
  mutating func rest() {
    offset = 0
  }

  /// How visible the arrow is: it fades in over the first `threshold` of the drag.
  static func arrowOpacity(offset: CGFloat) -> Double {
    Double(min(max(offset / SwipeToReplyDefaults.threshold, 0), 1))
  }

  /// Where the arrow's centre sits from the start edge: in the middle of the gap the content has
  /// moved away from, so it travels with the content's leading edge.
  static func arrowCentre(offset: CGFloat) -> CGFloat {
    offset / 2
  }
}

/// How a child of a swipeable row keeps its own horizontal drag: the row's swipe stands aside for
/// the touch from `claim` to `release`. It does nothing outside a row that swipes.
struct RowDragClaim {
  var claim: () -> Void = {}
  var release: () -> Void = {}
}

extension RowDragClaim {
  /// A row's claim over its swipe. A row that stops swiping takes no new claim and still releases:
  /// a touch claimed before may lift after, as the press on a voice note's track that starts a
  /// selection does.
  init(swipes: Bool, claim: @escaping () -> Void, release: @escaping () -> Void) {
    self.init(claim: swipes ? claim : {}, release: release)
  }
}

private struct RowDragClaimKey: EnvironmentKey {
  static var defaultValue: RowDragClaim { RowDragClaim() }
}

extension EnvironmentValues {
  var rowDragClaim: RowDragClaim {
    get { self[RowDragClaimKey.self] }
    set { self[RowDragClaimKey.self] = newValue }
  }
}

/// What a row says about its swipe: whether it can be swiped at all, what it does and how
/// VoiceOver reaches it.
struct SwipeToReplyConfiguration {
  /// False where a reply cannot be sent (a closed whistle, a group we left): no gesture and no
  /// action.
  var enabled: Bool
  let onReply: () -> Void
  /// The label of the "Reply" action.
  var replyLabel = L10n.string(.chatReplyAction)
  /// Whether VoiceOver reads the row as one element. An attachment bubble keeps its tiles
  /// separately focusable, so it passes false and a `description` for the container.
  var mergesDescendants = true
  var description: String?
}

extension View {
  /// Drag a message towards the end of the line (right, or left in a right-to-left layout) to reply
  /// to it.
  ///
  /// The content follows the finger up to `SwipeToReplyDefaults.maxDrag` and an arrow fades in
  /// behind it. Letting go past `SwipeToReplyDefaults.threshold` calls `onReply`; the content then
  /// springs back either way, and a tick marks the moment the drag passes the threshold. The drag
  /// is a pan recogniser on the list's scroll view that begins only for a horizontal move, so the
  /// list's vertical scroll and a child's own tap keep working. A child with a
  /// horizontal drag of its own claims the touch through `EnvironmentValues.rowDragClaim`.
  ///
  /// The drag starts anywhere on the row's full width, as nyx-android's `pointerInput` on the
  /// row's root does.
  ///
  /// The row also gets a "Reply" action, which is how VoiceOver and Switch Control reach the same
  /// thing without a gesture.
  func swipeToReply(_ configuration: SwipeToReplyConfiguration) -> some View {
    modifier(SwipeToReplyModifier(configuration: configuration))
  }
}

private struct SwipeToReplyModifier: ViewModifier {
  let configuration: SwipeToReplyConfiguration

  @State private var drag = SwipeToReplyDrag()
  /// Counts the ticks, which the haptic follows.
  @State private var ticks = 0
  @Environment(\.nyxTheme) private var theme
  @Environment(\.layoutDirection) private var layoutDirection

  func body(content: Content) -> some View {
    let direction: CGFloat = layoutDirection == .rightToLeft ? -1 : 1
    let row =
      content
      .background {
        SwipePanAttachment(
          enabled: configuration.enabled,
          layoutDirection: layoutDirection,
          onChanged: { translation in
            let events = drag.changed(translation: translation, layoutDirection: layoutDirection)
            if events.contains(.armed) { ticks += 1 }
          },
          onEnded: {
            let events = drag.ended()
            springBack()
            if events.contains(.reply) { configuration.onReply() }
          },
          onCancelled: {
            drag.cancelled()
            springBack()
          })
      }
      // The whole row takes the drag, not only the bubble: a short bubble sits at one edge, and
      // the swipe starts from the empty side as much as from the bubble
      .contentShape(Rectangle())
      .offset(x: drag.offset * direction)
      .background(alignment: .leading) {
        // Behind the content, at the start edge, so it shows in the gap the content left
        NyxIconView(icon: .arrowBackUp, size: SwipeToReplyDefaults.arrowSize)
          .foregroundStyle(theme.colorScheme.onSurface)
          .opacity(SwipeToReplyDrag.arrowOpacity(offset: drag.offset))
          .offset(
            x: (SwipeToReplyDrag.arrowCentre(offset: drag.offset)
              - SwipeToReplyDefaults.arrowSize / 2) * direction
          )
          .allowsHitTesting(false)
      }
      .sensoryFeedback(.impact, trigger: ticks)

    // One chain whether the swipe is on or off: an `if` on `enabled` would swap the row's
    // structural identity, and every bubble on screen would lose its state when the search opens
    // or a lock ends the reply
    return actionable(
      row
        .environment(
          \.rowDragClaim,
          RowDragClaim(
            swipes: configuration.enabled, claim: { drag.claim() }, release: { drag.release() })
        )
    )
  }

  /// `row` with the "Reply" action, when the swipe is on. A row that merges its parts is one
  /// element; one that keeps them (an attachment bubble's tiles, a quote that can be tapped) is a
  /// container with the `description`, so the action sits on a node VoiceOver can focus.
  @ViewBuilder
  private func actionable(_ row: some View) -> some View {
    if configuration.mergesDescendants {
      row
        .accessibilityElement(children: .combine)
        .accessibilityActions { replyAction }
    } else {
      row
        .accessibilityElement(children: .contain)
        .accessibilityLabel(configuration.description ?? "")
        .accessibilityActions { replyAction }
    }
  }

  /// The "Reply" action, which a row that cannot be replied to does not have.
  @ViewBuilder
  private var replyAction: some View {
    if configuration.enabled {
      Button(configuration.replyLabel) { configuration.onReply() }
    }
  }

  /// The content goes back to rest with a spring.
  private func springBack() {
    withAnimation(.spring()) { drag.rest() }
  }
}

/// Hangs the swipe's pan recogniser on the list's scroll view, and lets it begin only for a touch
/// that went down inside this row and moves across it. A SwiftUI `DragGesture` on a row of a
/// scroll view wins the touch from the scroll, so the swipe is a UIKit recogniser that stands
/// beside the scroll's own pan and the children's gestures.
private struct SwipePanAttachment: UIViewRepresentable {
  let enabled: Bool
  let layoutDirection: LayoutDirection
  let onChanged: (CGSize) -> Void
  let onEnded: () -> Void
  let onCancelled: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> AnchorView {
    let view = AnchorView()
    view.coordinator = context.coordinator
    context.coordinator.anchor = view
    return view
  }

  func updateUIView(_ view: AnchorView, context: Context) {
    let coordinator = context.coordinator
    coordinator.layoutDirection = layoutDirection
    coordinator.onChanged = onChanged
    coordinator.onEnded = onEnded
    coordinator.onCancelled = onCancelled
    coordinator.pan.isEnabled = enabled
  }

  static func dismantleUIView(_ view: AnchorView, coordinator: Coordinator) {
    coordinator.detach()
  }

  final class AnchorView: UIView {
    weak var coordinator: Coordinator?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil {
        coordinator?.detach()
      } else {
        coordinator?.attach(to: hostScrollView ?? window)
      }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

    private var hostScrollView: UIScrollView? {
      var view = superview
      while let current = view {
        if let scroll = current as? UIScrollView { return scroll }
        view = current.superview
      }
      return nil
    }
  }

  @MainActor
  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    weak var anchor: UIView?
    var layoutDirection = LayoutDirection.leftToRight
    var onChanged: (CGSize) -> Void = { _ in }
    var onEnded: () -> Void = {}
    var onCancelled: () -> Void = {}
    let pan = UIPanGestureRecognizer()
    private weak var host: UIView?
    private var touchInRow = false

    override init() {
      super.init()
      pan.delegate = self
      pan.cancelsTouchesInView = false
      pan.delaysTouchesBegan = false
      pan.delaysTouchesEnded = false
      pan.addTarget(self, action: #selector(panned))
    }

    func attach(to newHost: UIView?) {
      guard host !== newHost else { return }
      detach()
      newHost?.addGestureRecognizer(pan)
      host = newHost
    }

    func detach() {
      host?.removeGestureRecognizer(pan)
      host = nil
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
      let translation = pan.translation(in: nil)
      switch pan.state {
      case .began, .changed:
        onChanged(CGSize(width: translation.x, height: translation.y))
      case .ended:
        onEnded()
      case .cancelled, .failed:
        onCancelled()
      default:
        break
      }
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch
    ) -> Bool {
      guard let anchor else { return false }
      touchInRow = anchor.bounds.contains(touch.location(in: anchor))
      return touchInRow
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard touchInRow, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
      let translation = pan.translation(in: nil)
      let velocity = pan.velocity(in: nil)
      return SwipeToReplyDrag.shouldBegin(
        translation: CGSize(width: translation.x, height: translation.y),
        velocity: CGSize(width: velocity.x, height: velocity.y),
        layoutDirection: layoutDirection)
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
      true
    }
  }
}
