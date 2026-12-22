import SwiftUI
import UIKit

extension View {
  /// Raises the screen to full brightness while the view is shown, the app is active and
  /// `enabled`, so a code on screen is easy for another phone's camera. The brightness before
  /// comes back when the view goes, `enabled` ends or the app is no longer active.
  public func maxScreenBrightness(_ enabled: Bool = true) -> some View {
    modifier(MaxScreenBrightness(enabled: enabled))
  }
}

private struct MaxScreenBrightness: ViewModifier {
  let enabled: Bool

  @Environment(\.scenePhase) private var scenePhase
  @State private var saved: CGFloat?

  func body(content: Content) -> some View {
    content
      .onChange(of: enabled && scenePhase == .active, initial: true) { _, raised in
        if raised { raise() } else { restore() }
      }
      .onDisappear { restore() }
  }

  private var screen: UIScreen? {
    UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen
  }

  private func raise() {
    guard saved == nil, let screen else { return }
    saved = screen.brightness
    screen.brightness = 1
  }

  private func restore() {
    guard let previous = saved, let screen else { return }
    saved = nil
    screen.brightness = previous
  }
}
