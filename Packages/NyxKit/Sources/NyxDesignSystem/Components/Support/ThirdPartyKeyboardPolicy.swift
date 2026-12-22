import SwiftUI
import UIKit
import os

/// Whether the app lets the system load the keyboards of other apps: what the app answers to
/// `application(_:shouldAllowExtensionPointIdentifier:)`. A keyboard of another app can send what
/// it reads off to its developer once the user gives it Full Access, so a composer that must not
/// show its text to one, a whistle's always and a chat's when the user turned on the "Incognito
/// keyboard" switch, refuses them while it is on screen. nyx-android asks the keyboard not to
/// learn (`IME_FLAG_NO_PERSONALIZED_LEARNING`); iOS cannot ask, but it can refuse.
///
/// Each composer that blocks takes a block while it is shown (`blocksThirdPartyKeyboards(_:)`), and
/// the keyboards stay refused until every one has given its block back. Safe from any thread.
public final class ThirdPartyKeyboardPolicy: Sendable {
  private let blocks = OSAllocatedUnfairLock(initialState: 0)

  public init() {}

  /// Whether a composer blocks the keyboards of other apps right now.
  public var blocksKeyboards: Bool { blocks.withLock { $0 > 0 } }

  /// Whether the system may load an extension of `extensionPoint`: every one but a keyboard, and a
  /// keyboard while no composer blocks.
  public func allows(_ extensionPoint: UIApplication.ExtensionPointIdentifier) -> Bool {
    extensionPoint != .keyboard || !blocksKeyboards
  }

  /// A composer that blocks is on screen.
  public func beginBlocking() {
    blocks.withLock { $0 += 1 }
  }

  /// A composer that blocks has left. A call without a matching `beginBlocking()` changes nothing.
  public func endBlocking() {
    blocks.withLock { $0 = max(0, $0 - 1) }
  }
}

private struct ThirdPartyKeyboardPolicyKey: EnvironmentKey {
  static let defaultValue: ThirdPartyKeyboardPolicy? = nil
}

extension EnvironmentValues {
  /// The app's one `ThirdPartyKeyboardPolicy`, which the composition root sets. Nil until it is
  /// set, when no composer blocks anything.
  public var thirdPartyKeyboardPolicy: ThirdPartyKeyboardPolicy? {
    get { self[ThirdPartyKeyboardPolicyKey.self] }
    set { self[ThirdPartyKeyboardPolicyKey.self] = newValue }
  }
}

extension View {
  /// Refuses the keyboards of other apps while this view is on screen and `blocks` is true: the
  /// text field it marks is the composer. The block is taken when the view appears or `blocks`
  /// turns true, and given back when the view disappears or `blocks` turns false. A keyboard that
  /// is already up when the block starts is asked to reload.
  public func blocksThirdPartyKeyboards(_ blocks: Bool) -> some View {
    modifier(ThirdPartyKeyboardBlock(blocks: blocks))
  }
}

private struct ThirdPartyKeyboardBlock: ViewModifier {
  let blocks: Bool

  @Environment(\.thirdPartyKeyboardPolicy) private var policy
  @State private var isOnScreen = false
  @State private var holds = false

  func body(content: Content) -> some View {
    content
      .onAppear {
        isOnScreen = true
        sync()
      }
      .onDisappear {
        isOnScreen = false
        sync()
      }
      .onChange(of: blocks) { sync() }
  }

  /// Takes or gives back the block so that it is held exactly while the view is on screen and
  /// asks for it.
  private func sync() {
    guard let policy else { return }
    let wanted = isOnScreen && blocks
    if wanted && !holds {
      policy.beginBlocking()
      holds = true
      // Best effort: a keyboard of another app that is up takes the change at its next input view
      UIApplication.shared.sendAction(
        #selector(UIResponder.reloadInputViews), to: nil, from: nil, for: nil)
    } else if !wanted && holds {
      policy.endBlocking()
      holds = false
    }
  }
}
