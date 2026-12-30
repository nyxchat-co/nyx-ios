import SwiftUI
import UIKit

/// A window a SwiftUI view is shown in and taken out of, for a test of what the view's appearance
/// and disappearance set going, as `LayoutHost` is for a test of where its parts stand.
@MainActor
public final class WindowHost {
  private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
  private let controller: UIHostingController<AnyView>

  /// A host of `content`, not yet shown, in a window that takes `phone` as the phone's own
  /// appearance.
  public init(_ content: some View, phone: UIUserInterfaceStyle = .unspecified) {
    window.overrideUserInterfaceStyle = phone
    controller = UIHostingController(rootView: AnyView(content))
    window.rootViewController = controller
  }

  /// The window, to look for a view UIKit draws.
  public var rootWindow: UIWindow { window }

  /// Puts the view on screen and lets its appearance run.
  public func show() {
    window.makeKeyAndVisible()
    settle()
  }

  /// Takes the view off screen and lets its disappearance run.
  public func hide() {
    window.rootViewController = nil
    window.isHidden = true
    settle()
  }

  /// Lays the view out and lets the main run loop turn, so what is pending runs.
  public func settle() {
    for _ in 0..<5 {
      controller.view.setNeedsLayout()
      controller.view.layoutIfNeeded()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }
  }
}
