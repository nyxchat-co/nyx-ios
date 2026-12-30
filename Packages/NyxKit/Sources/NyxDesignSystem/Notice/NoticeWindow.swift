import SwiftUI
import UIKit

extension View {
  /// Puts the app's in-app notices above this view and gives it `notifier` in the environment.
  /// The banner lives in a window of its own over the scene, so it sits above a system sheet, a
  /// full-screen cover and a share sheet too, and takes no touch outside itself.
  public func inAppNotices(_ notifier: InAppNotifier) -> some View {
    modifier(InAppNoticesModifier(notifier: notifier))
  }
}

private struct InAppNoticesModifier: ViewModifier {
  let notifier: InAppNotifier

  @Environment(\.nyxTheme) private var theme
  @State private var scene: UIWindowScene?
  @State private var host = NoticeWindowHost()

  func body(content: Content) -> some View {
    content
      .environment(\.inAppNotifier, notifier)
      .background {
        NoticeSceneReader(onScene: { scene = $0 })
          .frame(width: 0, height: 0)
          .accessibilityHidden(true)
      }
      .onChange(of: scene, initial: true) { _, _ in update() }
      .onChange(of: theme) { _, _ in update() }
  }

  private func update() {
    guard let scene else { return }
    host.update(notifier: notifier, scene: scene, theme: theme)
  }
}

/// The window that carries the banner, above the app and the system's sheets and below the privacy
/// cover. It is always up and empty while no notice shows, and lets every touch through but
/// those on the banner. It does not take the key window from the app. A window of its own sits
/// outside the app's view hierarchy, so the theme and the locale are handed to it.
@MainActor
final class NoticeWindowHost {
  private var window: UIWindow?
  private var controller: UIHostingController<ThemedNoticeLayer>?
  private weak var scene: UIWindowScene?

  func update(notifier: InAppNotifier, scene: UIWindowScene, theme: NyxTheme) {
    if self.scene !== scene || window == nil {
      let window = PassthroughWindow(windowScene: scene)
      window.windowLevel = .alert
      let controller = UIHostingController(
        rootView: ThemedNoticeLayer(notifier: notifier, theme: theme))
      controller.view.backgroundColor = .clear
      window.rootViewController = controller
      window.isHidden = false
      self.window = window
      self.controller = controller
      self.scene = scene
    }
    controller?.rootView = ThemedNoticeLayer(notifier: notifier, theme: theme)
    window?.overrideUserInterfaceStyle = theme == .dark ? .dark : .light
  }
}

private struct ThemedNoticeLayer: View {
  let notifier: InAppNotifier
  let theme: NyxTheme

  var body: some View {
    NoticeLayer(notifier: notifier)
      .environment(\.nyxTheme, theme)
      .appLocale()
  }
}

/// A window whose empty parts are not there to a touch: it hands the touch to the window below.
private final class PassthroughWindow: UIWindow {
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    return hit === rootViewController?.view ? nil : hit
  }
}

/// Reports the window scene of the view it sits in, once it is in a window.
private struct NoticeSceneReader: UIViewRepresentable {
  let onScene: @MainActor (UIWindowScene?) -> Void

  func makeUIView(context: Context) -> SceneView {
    let view = SceneView()
    view.onScene = onScene
    return view
  }

  func updateUIView(_ view: SceneView, context: Context) {
    view.onScene = onScene
  }

  final class SceneView: UIView {
    var onScene: (@MainActor (UIWindowScene?) -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      onScene?(window?.windowScene)
    }
  }
}
