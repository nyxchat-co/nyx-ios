import SwiftUI
import UIKit

/// Where `View.reportsFrame(_:to:)` writes the frames of the views it marks.
@MainActor
public final class FrameRecorder {
  public private(set) var frames: [String: CGRect] = [:]

  public init() {}

  public func record(_ frame: CGRect, as id: String) {
    frames[id] = frame
  }
}

extension View {
  /// Reports this view's frame, in the hosting window's coordinates, to `recorder` as `id`.
  public func reportsFrame(_ id: String, to recorder: FrameRecorder) -> some View {
    onGeometryChange(
      for: CGRect.self, of: { $0.frame(in: .global) },
      action: { frame in recorder.record(frame, as: id) })
  }
}

/// Lays a SwiftUI view out in a window of a given size and lets its geometry reports run, so a
/// test can read the frames a layout gave: the stand-in for Robolectric's `ComposeSemanticsHost`,
/// which nyx-android's layout tests read bounds from.
@MainActor
public enum LayoutHost {
  /// An iPhone SE and an iPhone 15 turned sideways.
  public nonisolated static let sidewaysPhones = [
    CGSize(width: 667, height: 375), CGSize(width: 852, height: 393),
  ]

  /// The insets of a notched phone turned sideways.
  public nonisolated static let notchedLandscapeInsets = UIEdgeInsets(
    top: 0, left: 59, bottom: 21, right: 59)

  /// The size `content` takes when it is offered `proposal` (`width` and `height` of `.infinity`
  /// for no limit), as a parent's layout asks it, without a window.
  public static func fittingSize<Content: View>(of content: Content, proposal: CGSize) -> CGSize {
    UIHostingController(rootView: content).sizeThatFits(in: proposal)
  }

  /// Hosts `content` in a window of `size` with the top leading corner at the origin, and returns
  /// once it has been laid out and its frames reported to the recorder `content` was given. The
  /// window has no safe area unless `safeAreaInsets` gives it one, which the content then lays
  /// itself out against as it does on a device. Returns the content size of each scroll view the
  /// layout holds, outermost first: a view whose frame lies inside one is reachable by scrolling.
  @discardableResult
  public static func layOut<Content: View>(
    _ content: Content, size: CGSize, safeAreaInsets: UIEdgeInsets = .zero
  ) -> [CGSize] {
    layOutScrollViews(content, size: size, safeAreaInsets: safeAreaInsets).map(\.content)
  }

  /// `layOut`, with the visible size of each scroll view beside its content size: a scroll view
  /// scrolls when its content is taller than its viewport, which a bar pinned beside it (a bottom
  /// action bar) makes shorter than the window.
  public static func layOutScrollViews<Content: View>(
    _ content: Content, size: CGSize, safeAreaInsets: UIEdgeInsets = .zero
  ) -> [(content: CGSize, viewport: CGSize)] {
    // Outside a safe area the content is the window's size and ignores the window's; inside one it
    // takes the room the insets leave.
    let framed =
      safeAreaInsets == .zero
      ? AnyView(
        content.frame(width: size.width, height: size.height, alignment: .topLeading)
          .ignoresSafeArea())
      : AnyView(content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
    let controller = UIHostingController(rootView: framed)
    if safeAreaInsets == .zero { controller.safeAreaRegions = [] }
    let window = UIWindow(frame: CGRect(origin: .zero, size: size))
    window.rootViewController = controller
    window.makeKeyAndVisible()
    if safeAreaInsets != .zero {
      // The simulator's window carries the screen's own insets; the controller is given what
      // brings the total to `safeAreaInsets`.
      controller.view.layoutIfNeeded()
      let own = controller.view.safeAreaInsets
      controller.additionalSafeAreaInsets = UIEdgeInsets(
        top: safeAreaInsets.top - own.top, left: safeAreaInsets.left - own.left,
        bottom: safeAreaInsets.bottom - own.bottom, right: safeAreaInsets.right - own.right)
    }
    for _ in 0..<5 {
      controller.view.setNeedsLayout()
      controller.view.layoutIfNeeded()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    let scrollSizes = scrollViews(in: controller.view).map {
      (content: $0.contentSize, viewport: Self.visibleSize(of: $0))
    }
    window.isHidden = true
    return scrollSizes
  }

  /// The room a scroll view shows its content in: its bounds less the insets a pinned bar takes.
  private static func visibleSize(of scrollView: UIScrollView) -> CGSize {
    let inset = scrollView.adjustedContentInset
    return CGSize(
      width: scrollView.bounds.width - inset.left - inset.right,
      height: scrollView.bounds.height - inset.top - inset.bottom)
  }

  private static func scrollViews(in view: UIView) -> [UIScrollView] {
    let own = (view as? UIScrollView).map { [$0] } ?? []
    return own + view.subviews.flatMap { scrollViews(in: $0) }
  }
}
