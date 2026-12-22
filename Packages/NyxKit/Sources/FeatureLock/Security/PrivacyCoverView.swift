import NyxDesignSystem
import NyxDomain
import SwiftUI
import UIKit

/// When the privacy cover hides the app: the iOS counterpart of the `FLAG_SECURE` nyx-android
/// sets on its activity window (`MainActivity.applyScreenCaptureProtection`) and on every dialog
/// window, behind the same "Screen security" switch.
///
/// `FLAG_SECURE` keeps the screen out of the recents thumbnail, screenshots, screen recordings and
/// non-secure displays. iOS has no such flag, so the app covers itself instead:
/// - while the scene is not active, which takes in the moment iOS snapshots the app for the app
///   switcher, so the snapshot shows the cover;
/// - while the scene is captured: recorded, mirrored or sent over AirPlay.
///
/// System UI the app itself opened (`OwnSystemUIPresence`) makes the scene inactive too, and the cover
/// stays down for it: the person has not left. Going to the background from there covers at once, so
/// the snapshot never shows the app; only the live card of the app switcher does, until the prompt
/// or sheet has closed.
///
/// A screenshot cannot be blocked on iOS: the app hears of one only after it is taken
/// (`docs/parity.md`). Hosting the content in a secure text field's canvas, the trick that blanks
/// screenshots, was left out: it rests on the field's private view hierarchy, Apple's engineers say
/// `isSecureTextEntry` is not meant for it and reports say it stopped working on iOS 18, and it
/// would move the whole navigation, sheets and keyboard of the app under that view.
///
/// The cover is a window of its own (`PrivacyCoverWindow`), above every other window of the scene,
/// alerts included, so what the system presents over the app (the share sheet, a picker, an alert)
/// is hidden in the snapshot too. Until the scene is known, a cover drawn in the app's own view
/// stands in, so the app never draws a frame uncovered.
///
/// The capture state is unknown until the cover's view is in a window and has read it, one
/// main-actor turn later; until then the cover counts the scene as captured, failing closed, so an
/// app opened during a recording never draws a frame uncovered.
public enum PrivacyCover {
  /// The capture state the cover starts from: unknown.
  static let initialIsCaptured: Bool? = nil

  /// Whether the cover hides the app in `scenePhase` while the scene is captured, not captured,
  /// or not known yet (nil), which counts as captured.
  public static func isCovered(scenePhase: ScenePhase, isCaptured: Bool?) -> Bool {
    scenePhase != .active || isCaptured != false
  }

  /// Whether `state` is a capture: only `.active` is. `.unspecified`, a view not in a scene yet,
  /// is not.
  static func isCaptured(_ state: UISceneCaptureState) -> Bool {
    state == .active
  }
}

extension View {
  /// Draws `PrivacyCoverView` over this view, and hides it from VoiceOver, while
  /// `PrivacyCover.isCovered(scenePhase:isCaptured:)` holds for its scene.
  ///
  /// The composition root applies it once, to the root of the scene, while `isEnabled`, which is
  /// the "Screen security" switch. The app's dialogs and modals draw inside that root and are covered with it; a
  /// sheet the system presents over the root draws above the cover.
  public func privacyCover(isEnabled: Bool = true) -> some View {
    modifier(PrivacyCoverModifier(isEnabled: isEnabled))
  }
}

/// The window that carries the cover, above `.alert`, in the scene of the app. It is made hidden,
/// with its view laid out, as soon as the scene is known, so showing it is one assignment; it does
/// not take the key window from the app, but its own content takes every touch while it shows.
/// A window of its own sits outside the app's view hierarchy, so the theme is handed to it.
@MainActor
public final class PrivacyCoverWindow {
  private enum Activation {
    case active
    case inactive
    case background
  }

  /// Above `.alert`, the highest level a system alert draws at.
  public static let level = UIWindow.Level.alert + 1

  /// The window, once a scene is known.
  private(set) var window: UIWindow?
  private var scene: NSObject?
  private var isEnabled = false
  private var controller: UIHostingController<ThemedCover>?
  private var isCaptured = PrivacyCover.initialIsCaptured
  private var activation = Activation.active
  /// The cover went up while the scene was not active, and stays until it is active again.
  private var isHeld = false
  /// Waits for the system UI that keeps the cover down to be gone.
  private var excuse: Task<Void, Never>?
  /// Read by `deinit` too, which runs wherever the last reference goes, after every use.
  nonisolated(unsafe) private var observers: [any NSObjectProtocol] = []
  private let makeWindow: @MainActor (NSObject) -> UIWindow
  private let center: NotificationCenter
  private let ownUI: OwnSystemUIPresence

  /// `makeWindow` builds the window in a scene (a `UIWindowScene`); a test hands its own, for a
  /// scene it cannot make, and a center of its own: the system's observers of a scene that is no
  /// scene fail when they hear of its activation.
  public init(
    makeWindow: @escaping @MainActor (NSObject) -> UIWindow = {
      ($0 as? UIWindowScene).map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
    },
    center: NotificationCenter = .default,
    ownUI: OwnSystemUIPresence = .shared
  ) {
    self.makeWindow = makeWindow
    self.center = center
    self.ownUI = ownUI
  }

  deinit {
    for observer in observers { center.removeObserver(observer) }
  }

  /// The theme the cover is drawn in, once a scene is known.
  var theme: NyxTheme? { controller?.rootView.theme }

  /// Whether the cover is on screen.
  public var isShowing: Bool { window.map { !$0.isHidden } ?? false }

  /// Shows or hides the cover in `scene`. `isEnabled` is false while the user has turned the
  /// "Screen security" switch off, and then the cover never shows. Whether the scene is active comes
  /// from its own notifications, which are ahead of SwiftUI's scene phase. The cover is drawn in
  /// `theme`, the app's.
  public func update(isCaptured: Bool?, scene: NSObject, isEnabled: Bool, theme: NyxTheme) {
    self.isEnabled = isEnabled
    self.isCaptured = isCaptured
    prepare(in: scene, theme: theme)
    if let controller, controller.rootView.theme != theme {
      controller.rootView = ThemedCover(theme: theme)
      controller.view.layoutIfNeeded()
    }
    apply()
  }

  /// Puts the cover up or down for what is known now.
  func apply() {
    excuse?.cancel()
    guard isEnabled else {
      isHeld = false
      hide()
      return
    }
    let isExcused = activation == .inactive && !isHeld && ownUI.excusesInactive
    if activation != .active && !isExcused { isHeld = true }
    if isHeld || isCaptured != false { show() } else { hide() }
    guard isExcused else { return }
    excuse = Task { [weak self, ownUI] in
      while ownUI.excusesInactive {
        guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
      }
      self?.apply()
    }
  }

  private func prepare(in scene: NSObject, theme: NyxTheme) {
    if self.scene === scene, window != nil { return }
    hide()
    self.scene = scene
    let window = makeWindow(scene)
    window.windowLevel = Self.level
    let controller = UIHostingController(rootView: ThemedCover(theme: theme))
    controller.view.backgroundColor = .clear
    window.rootViewController = controller
    window.isHidden = true
    controller.view.layoutIfNeeded()
    self.window = window
    self.controller = controller
    isHeld = false
    activation =
      switch (scene as? UIScene)?.activationState {
      case .foregroundActive, nil: .active
      case .background: .background
      default: .inactive
      }
    for observer in observers { center.removeObserver(observer) }
    observers = [
      observe(UIScene.willDeactivateNotification, of: scene) {
        $0.activation = .inactive
        $0.ownUI.sceneActive(false)
      },
      observe(UIScene.didEnterBackgroundNotification, of: scene) { $0.activation = .background },
      observe(UIScene.didActivateNotification, of: scene) {
        $0.activation = .active
        $0.isHeld = false
        $0.ownUI.sceneActive(true)
      },
    ]
  }

  private func observe(
    _ name: Notification.Name, of scene: NSObject,
    change: @escaping @MainActor (PrivacyCoverWindow) -> Void
  ) -> any NSObjectProtocol {
    center.addObserver(forName: name, object: scene, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        change(self)
        self.apply()
      }
    }
  }

  private func show() {
    guard let window, window.isHidden else { return }
    window.isHidden = false
  }

  private func hide() {
    guard let window, !window.isHidden else { return }
    window.isHidden = true
  }
}

private struct ThemedCover: View {
  let theme: NyxTheme

  var body: some View {
    PrivacyCoverView().environment(\.nyxTheme, theme)
  }
}

/// The cover: the app's background with the logo in its middle, and nothing else.
public struct PrivacyCoverView: View {
  @Environment(\.nyxTheme) private var theme
  /// The side of the logo, 80 points, as the login screen draws it.
  static let logoSize: CGFloat = .ui(80)

  public init() {}

  public var body: some View {
    ZStack {
      theme.colors.background.color.ignoresSafeArea()
      NyxLogo()
        .foregroundStyle(theme.colors.content)
        .frame(width: Self.logoSize, height: Self.logoSize)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityHidden(true)
  }
}

private struct PrivacyCoverModifier: ViewModifier {
  let isEnabled: Bool

  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.nyxTheme) private var theme
  @State private var isCaptured = PrivacyCover.initialIsCaptured
  @State private var scene: UIWindowScene?
  @State private var coverWindow = PrivacyCoverWindow()

  func body(content: Content) -> some View {
    let isCovered =
      isEnabled && PrivacyCover.isCovered(scenePhase: scenePhase, isCaptured: isCaptured)
    content
      .accessibilityHidden(isCovered)
      // The stand-in, until the scene is known and the window of its own can carry the cover.
      .overlay {
        if isCovered && scene == nil { PrivacyCoverView() }
      }
      .background {
        SceneCaptureStateReader(onChange: { isCaptured = $0 }, onScene: { scene = $0 })
          .frame(width: 0, height: 0)
          .accessibilityHidden(true)
      }
      .onChange(of: isCaptured, initial: true) { _, _ in updateWindow() }
      .onChange(of: isEnabled) { _, _ in updateWindow() }
      .onChange(of: scene) { _, _ in updateWindow() }
      .onChange(of: theme) { _, _ in updateWindow() }
  }

  private func updateWindow() {
    guard let scene else { return }
    coverWindow.update(isCaptured: isCaptured, scene: scene, isEnabled: isEnabled, theme: theme)
  }
}

/// Reports whether the scene it is drawn in is captured, from the `sceneCaptureState` trait,
/// once it is in a window and on each change while it is in one.
private struct SceneCaptureStateReader: UIViewRepresentable {
  let onChange: @MainActor (Bool) -> Void
  let onScene: @MainActor (UIWindowScene?) -> Void

  func makeUIView(context: Context) -> SceneCaptureStateView {
    let view = SceneCaptureStateView()
    view.onChange = onChange
    view.onScene = onScene
    return view
  }

  func updateUIView(_ view: SceneCaptureStateView, context: Context) {
    view.onChange = onChange
    view.onScene = onScene
  }
}

private final class SceneCaptureStateView: UIView {
  var onChange: (@MainActor (Bool) -> Void)?
  var onScene: (@MainActor (UIWindowScene?) -> Void)?
  /// The last value reported, so a trait change that leaves it reports nothing.
  private var reported: Bool?

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    registerForTraitChanges([UITraitSceneCaptureState.self]) {
      (view: SceneCaptureStateView, _: UITraitCollection) in
      view.report()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    report()
    // A turn later, for the reason `report()` gives.
    let scene = window?.windowScene
    Task { @MainActor [onScene] in onScene?(scene) }
  }

  private func report() {
    // Out of a window the trait reads `.unspecified`, which says nothing of the scene.
    guard window != nil else { return }
    let isCaptured = PrivacyCover.isCaptured(traitCollection.sceneCaptureState)
    guard isCaptured != reported else { return }
    reported = isCaptured
    // A turn later: UIKit calls this while SwiftUI lays the view out, where state must not
    // change.
    Task { @MainActor [onChange] in onChange?(isCaptured) }
  }
}

#Preview("PrivacyCoverView") {
  PrivacyCoverView()
}
