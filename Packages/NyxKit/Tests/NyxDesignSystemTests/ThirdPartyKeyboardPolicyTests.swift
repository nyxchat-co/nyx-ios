import SwiftUI
import Testing
import UIKit

@testable import NyxDesignSystem

/// What the app tells the system about keyboard extensions (`application(_:shouldAllowExtensionPoint
/// Identifier:)`): a keyboard of another app is refused while a composer that blocks them is on
/// screen, and every other extension point is left to the system. The iOS side of nyx-android's
/// `IME_FLAG_NO_PERSONALIZED_LEARNING`, which iOS has no counterpart of.
@MainActor
@Suite
struct ThirdPartyKeyboardPolicyTests {
  @Test("should allow every extension point while no composer blocks keyboards")
  func allowsWhileNothingBlocks() {
    let policy = ThirdPartyKeyboardPolicy()

    #expect(policy.allows(.keyboard))
    #expect(policy.allows(.init(rawValue: "com.apple.fileprovider-nonui")))
    #expect(!policy.blocksKeyboards)
  }

  @Test("should refuse keyboard extensions and only those while a composer blocks them")
  func refusesKeyboards() {
    let policy = ThirdPartyKeyboardPolicy()

    policy.beginBlocking()

    #expect(policy.blocksKeyboards)
    #expect(!policy.allows(.keyboard))
    #expect(policy.allows(.init(rawValue: "com.apple.fileprovider-nonui")))
  }

  @Test("should keep blocking until every composer that blocks has left")
  func countsComposers() {
    let policy = ThirdPartyKeyboardPolicy()

    policy.beginBlocking()
    policy.beginBlocking()
    policy.endBlocking()
    #expect(!policy.allows(.keyboard), "one composer is still on screen")

    policy.endBlocking()
    #expect(policy.allows(.keyboard))
  }

  @Test("should not go below none when a composer ends twice")
  func neverNegative() {
    let policy = ThirdPartyKeyboardPolicy()

    policy.endBlocking()
    policy.beginBlocking()

    #expect(!policy.allows(.keyboard))
  }

  @Test("should block from a view that asks for it while it is on screen, and not after")
  func viewHoldsTheBlockWhileOnScreen() {
    let policy = ThirdPartyKeyboardPolicy()
    let host = KeyboardBlockHost(policy: policy, blocks: true)

    host.show()
    #expect(!policy.allows(.keyboard))

    host.hide()
    #expect(policy.allows(.keyboard))
  }

  @Test("should not block from a view that does not ask for it")
  func viewThatDoesNotAskLeavesKeyboards() {
    let policy = ThirdPartyKeyboardPolicy()
    let host = KeyboardBlockHost(policy: policy, blocks: false)

    host.show()

    #expect(policy.allows(.keyboard))
    host.hide()
  }

  @Test("should follow the flag while on screen, taking and giving the block back")
  func viewFollowsTheFlag() {
    let policy = ThirdPartyKeyboardPolicy()
    let host = KeyboardBlockHost(policy: policy, blocks: false)
    host.show()
    #expect(policy.allows(.keyboard))

    host.model.blocks = true
    host.settle()
    #expect(!policy.allows(.keyboard))

    host.model.blocks = false
    host.settle()
    #expect(policy.allows(.keyboard))
    host.hide()
  }

  @Test("should end its block once, however often it is shown and hidden")
  func balancedOverRepeatedAppearances() {
    let policy = ThirdPartyKeyboardPolicy()
    let host = KeyboardBlockHost(policy: policy, blocks: true)

    host.show()
    host.hide()
    host.show()
    host.hide()

    #expect(policy.allows(.keyboard))
  }

  @Test("should do nothing without a policy in the environment")
  func noPolicy() {
    let host = KeyboardBlockHost(policy: nil, blocks: true)

    host.show()
    host.hide()
  }
}

/// A window that shows or hides a view marked `blocksThirdPartyKeyboards`, over a policy in its
/// environment, and runs what the appearance sets going.
@MainActor
private final class KeyboardBlockHost {
  @Observable
  final class Model {
    var blocks: Bool
    init(blocks: Bool) { self.blocks = blocks }
  }

  struct Content: View {
    let model: Model
    var body: some View {
      Color.clear.blocksThirdPartyKeyboards(model.blocks)
    }
  }

  let model: Model
  private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
  private let controller: UIHostingController<AnyView>

  init(policy: ThirdPartyKeyboardPolicy?, blocks: Bool) {
    model = Model(blocks: blocks)
    controller = UIHostingController(
      rootView: AnyView(Content(model: model).environment(\.thirdPartyKeyboardPolicy, policy)))
    window.rootViewController = controller
  }

  func show() {
    window.makeKeyAndVisible()
    settle()
  }

  func hide() {
    window.rootViewController = nil
    window.isHidden = true
    settle()
  }

  func settle() {
    for _ in 0..<5 {
      controller.view.setNeedsLayout()
      controller.view.layoutIfNeeded()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }
  }
}
