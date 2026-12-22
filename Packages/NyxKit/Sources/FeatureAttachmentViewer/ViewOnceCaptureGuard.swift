import NyxDesignSystem
import SwiftUI
import UIKit

/// What keeps a view-once item out of a capture on iOS.
///
/// Android sets `FLAG_SECURE` on the window, which the system honours for every capture. iOS has
/// no such flag, so the viewer draws nothing while the scene is captured (recorded, mirrored or
/// sent over AirPlay), and its capture state is read before the first frame, unknown counting as
/// captured. That is a guard and not a prevention: a screenshot cannot be refused on iOS and the
/// app hears of it only after it is taken, and a camera pointed at the screen sees what the screen
/// shows (`docs/parity.md`).
enum ViewOnceCaptureGuard {
  /// The capture state the viewer starts from: unknown.
  static let initialIsCaptured: Bool? = nil

  /// Whether the viewer draws nothing: a view-once item in a scene that is captured or not known
  /// yet (nil), which counts as captured.
  static func isBlank(viewOnce: Bool, isCaptured: Bool?) -> Bool {
    viewOnce && isCaptured != false
  }

  /// Whether `phase` ends the look: the screen left the foreground. A scene that is merely
  /// inactive (a system alert, the control centre) does not.
  static func endsLook(_ phase: ScenePhase) -> Bool {
    phase == .background
  }

  /// Whether `state` is a capture: only `.active` is.
  static func isCaptured(_ state: UISceneCaptureState) -> Bool {
    state == .active
  }
}

extension View {
  /// Blanks this view, and hides it from VoiceOver, while `ViewOnceCaptureGuard.isBlank` holds.
  func viewOnceCaptureGuard(viewOnce: Bool) -> some View {
    modifier(ViewOnceCaptureModifier(viewOnce: viewOnce))
  }
}

private struct ViewOnceCaptureModifier: ViewModifier {
  let viewOnce: Bool

  @State private var isCaptured = ViewOnceCaptureGuard.initialIsCaptured

  func body(content: Content) -> some View {
    let blank = ViewOnceCaptureGuard.isBlank(viewOnce: viewOnce, isCaptured: isCaptured)
    content
      .opacity(blank ? 0 : 1)
      .accessibilityHidden(blank)
      .background {
        if viewOnce {
          CaptureStateReader(onChange: { isCaptured = $0 })
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
      }
  }
}

/// Reports whether the scene it is drawn in is captured, from the `sceneCaptureState` trait, once
/// it is in a window and on each change while it is in one.
private struct CaptureStateReader: UIViewRepresentable {
  let onChange: @MainActor (Bool) -> Void

  func makeUIView(context: Context) -> CaptureStateView {
    let view = CaptureStateView()
    view.onChange = onChange
    return view
  }

  func updateUIView(_ view: CaptureStateView, context: Context) {
    view.onChange = onChange
  }
}

private final class CaptureStateView: UIView {
  var onChange: (@MainActor (Bool) -> Void)?
  /// The last value reported, so a trait change that leaves it reports nothing.
  private var reported: Bool?

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    registerForTraitChanges([UITraitSceneCaptureState.self]) {
      (view: CaptureStateView, _: UITraitCollection) in
      view.report()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    report()
  }

  private func report() {
    // Out of a window the trait reads `.unspecified`, which says nothing of the scene.
    guard window != nil else { return }
    let isCaptured = ViewOnceCaptureGuard.isCaptured(traitCollection.sceneCaptureState)
    guard isCaptured != reported else { return }
    reported = isCaptured
    // A turn later: UIKit calls this while SwiftUI lays the view out, where state must not change.
    Task { @MainActor [onChange] in onChange?(isCaptured) }
  }
}
