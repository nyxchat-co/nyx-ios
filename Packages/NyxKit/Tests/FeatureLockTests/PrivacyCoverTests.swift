import NyxDesignSystem
import NyxDomain
import SwiftUI
import Testing
import UIKit
import os

@testable import FeatureLock

/// When the privacy cover hides the app, in place of Android's `FLAG_SECURE`: whenever the scene
/// is not active, which takes in the app switcher's snapshot, and whenever it is captured.
struct PrivacyCoverTests {
  @Test(
    "should cover the app unless the scene is active and not captured",
    arguments: [
      (ScenePhase.active, false, false), (.active, true, true), (.inactive, false, true),
      (.inactive, true, true), (.background, false, true), (.background, true, true),
    ])
  func covered(scenePhase: ScenePhase, isCaptured: Bool, expected: Bool) {
    #expect(PrivacyCover.isCovered(scenePhase: scenePhase, isCaptured: isCaptured) == expected)
  }

  @Test(
    "should read only an active capture as captured",
    arguments: [
      (UISceneCaptureState.active, true), (.inactive, false), (.unspecified, false),
    ])
  func captured(state: UISceneCaptureState, expected: Bool) {
    #expect(PrivacyCover.isCaptured(state) == expected)
  }

  @Test("should start covered, counting a capture state not read yet as captured")
  func startsCovered() {
    #expect(PrivacyCover.initialIsCaptured == nil)
    #expect(PrivacyCover.isCovered(scenePhase: .active, isCaptured: PrivacyCover.initialIsCaptured))
    #expect(PrivacyCover.isCovered(scenePhase: .background, isCaptured: nil))
  }
}

/// The window that carries the cover (IA9): above every alert, shown when the scene is covered.
/// The tests make no scene, which the unit tests' host has none of, and hand the cover a token in
/// its place, with a window made without one.
@MainActor
struct PrivacyCoverWindowTests {
  private let center = NotificationCenter()

  private func cover(ownUI: OwnSystemUIPresence = OwnSystemUIPresence()) -> PrivacyCoverWindow {
    PrivacyCoverWindow(
      makeWindow: { _ in UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844)) },
      center: center, ownUI: ownUI)
  }

  @Test("should draw above the level of a system alert")
  func levelIsAboveAlerts() {
    #expect(PrivacyCoverWindow.level > .alert)
  }

  @Test("should show the cover in a window of its own when covered, and hide it when not")
  func showsAndHides() {
    // Given
    let cover = cover()
    let scene = NSObject()

    // When the scene is covered
    cover.update(isCaptured: true, scene: scene, isEnabled: true, theme: .dark)

    // Then the window is up, above the alerts, with the cover in it
    #expect(cover.isShowing)
    #expect(cover.window?.windowLevel == PrivacyCoverWindow.level)
    #expect(cover.window?.rootViewController != nil)

    // When it is not
    cover.update(isCaptured: false, scene: scene, isEnabled: true, theme: .dark)

    // Then
    #expect(!cover.isShowing)
  }

  @Test("should be hidden, and made ahead, while the scene is not covered")
  func hiddenWhenUncovered() {
    let cover = cover()

    cover.update(isCaptured: false, scene: NSObject(), isEnabled: true, theme: .dark)

    #expect(!cover.isShowing)
    #expect(cover.window != nil, "the window is made ahead, so showing it is one assignment")
  }

  @Test("should show at once when its scene resigns active")
  func showsWhenTheSceneResignsActive() {
    // Given a cover that is not showing
    let cover = cover()
    let scene = NSObject()
    cover.update(isCaptured: false, scene: scene, isEnabled: true, theme: .dark)

    // When the scene is about to resign active
    center.post(name: UIScene.willDeactivateNotification, object: scene)

    // Then it shows without waiting for the scene phase
    #expect(cover.isShowing)
  }

  /// The app's own system UI over a clock the test moves.
  private func ownUI() -> (presence: OwnSystemUIPresence, pass: (Duration) -> Void) {
    let clock = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
    return (
      OwnSystemUIPresence(now: { clock.withLock { $0 } }),
      { step in clock.withLock { $0 += step } }
    )
  }

  @Test("should stay down for system UI the app opened, until well after it has answered")
  func staysDownForOwnSystemUI() {
    let (presence, pass) = ownUI()
    let cover = cover(ownUI: presence)
    let scene = NSObject()
    cover.update(isCaptured: false, scene: scene, isEnabled: true, theme: .dark)

    presence.begin()
    center.post(name: UIScene.willDeactivateNotification, object: scene)
    #expect(!cover.isShowing)
    presence.end()
    pass(.seconds(2))
    cover.apply()
    #expect(!cover.isShowing, "the closing animation still runs")
    center.post(name: UIScene.didActivateNotification, object: scene)
    #expect(!cover.isShowing)

    center.post(name: UIScene.willDeactivateNotification, object: scene)
    #expect(cover.isShowing, "the person leaving right after covers as always")
  }

  @Test("should cover when the scene is still inactive long after the app's system UI answered")
  func coversOnceTheExcuseIsOver() {
    let (presence, pass) = ownUI()
    let cover = cover(ownUI: presence)
    let scene = NSObject()
    cover.update(isCaptured: false, scene: scene, isEnabled: true, theme: .dark)
    presence.begin()
    center.post(name: UIScene.willDeactivateNotification, object: scene)
    presence.end()
    pass(.seconds(4))
    cover.apply()
    #expect(cover.isShowing)

    presence.begin()
    cover.apply()
    #expect(cover.isShowing, "a cover that is up stays until the scene is active")
  }

  @Test("should cover at once when the person leaves from system UI of the app")
  func coversWhenLeftFromOwnSystemUI() {
    for leave in ["background", "system cancel", "capture"] {
      let (presence, _) = ownUI()
      let cover = cover(ownUI: presence)
      let scene = NSObject()
      cover.update(isCaptured: false, scene: scene, isEnabled: true, theme: .dark)
      presence.begin()
      center.post(name: UIScene.willDeactivateNotification, object: scene)

      switch leave {
      case "background":
        center.post(name: UIScene.didEnterBackgroundNotification, object: scene)
      case "system cancel":
        presence.end(userLeft: true)
        cover.apply()
      default:
        cover.update(isCaptured: true, scene: scene, isEnabled: true, theme: .dark)
      }

      #expect(cover.isShowing, "\(leave)")
    }
  }

  @Test("should not show on resign active while screen security is off")
  func staysDownWhenDisabled() {
    // Given the switch off
    let cover = cover()
    let scene = NSObject()
    cover.update(isCaptured: false, scene: scene, isEnabled: false, theme: .dark)

    // When
    center.post(name: UIScene.willDeactivateNotification, object: scene)

    // Then
    #expect(!cover.isShowing)
  }

  @Test(
    "should stop covering on resign active once the switch is turned off live, and cover again once it is back on"
  )
  func followsTheSwitchLive() {
    // Given a cover that was made while the switch was on
    let cover = cover()
    let scene = NSObject()
    cover.update(isCaptured: false, scene: scene, isEnabled: true, theme: .dark)

    // When the switch goes off and the scene resigns active
    cover.update(isCaptured: false, scene: scene, isEnabled: false, theme: .dark)
    center.post(name: UIScene.willDeactivateNotification, object: scene)

    // Then nothing covers
    #expect(!cover.isShowing)

    // When the switch goes on again and the scene resigns active
    cover.update(isCaptured: false, scene: scene, isEnabled: true, theme: .dark)
    center.post(name: UIScene.willDeactivateNotification, object: scene)

    // Then the first resign covers
    #expect(cover.isShowing)
  }

  @Test("should come down when its scene is active again")
  func hidesWhenTheSceneIsActiveAgain() {
    // Given a cover that the resign active showed
    let cover = cover()
    let scene = NSObject()
    cover.update(isCaptured: false, scene: scene, isEnabled: true, theme: .dark)
    center.post(name: UIScene.willDeactivateNotification, object: scene)
    #expect(cover.isShowing)

    // When the scene is active again
    center.post(name: UIScene.didActivateNotification, object: scene)

    // Then the cover no longer takes the touches of the lock screen under it
    #expect(!cover.isShowing)
  }

  @Test("should stay up when its scene is active again while the scene is still captured")
  func staysWhileCaptured() {
    let cover = cover()
    let scene = NSObject()
    cover.update(isCaptured: true, scene: scene, isEnabled: true, theme: .dark)

    center.post(name: UIScene.didActivateNotification, object: scene)

    #expect(cover.isShowing)
  }

  @Test("should ignore the resign active of another scene")
  func ignoresOtherScenes() {
    // Given
    let cover = cover()
    cover.update(isCaptured: false, scene: NSObject(), isEnabled: true, theme: .dark)

    // When another scene resigns
    center.post(name: UIScene.willDeactivateNotification, object: NSObject())

    // Then
    #expect(!cover.isShowing)
  }

  @Test("should draw in the theme it is given, and in the new one when it changes")
  func followsTheTheme() {
    // Given a cover made in the dark theme
    let cover = cover()
    let scene = NSObject()
    cover.update(isCaptured: false, scene: scene, isEnabled: true, theme: .dark)
    #expect(cover.theme == .dark)

    // When the app turns light, and the scene is covered
    cover.update(isCaptured: true, scene: scene, isEnabled: true, theme: .light)

    // Then the window draws in the light theme
    #expect(cover.theme == .light)
  }
}

/// The switch the cover follows: on by default, and moved at once by a change of the store.
@MainActor
struct ScreenSecurityModelTests {
  @Test("should start on and follow the store when the user turns it off")
  func followsTheStore() async throws {
    let store = ScreenSecurityStore(preferences: MemoryPreferences())
    let model = ScreenSecurityModel(store: store)
    #expect(model.isEnabled)

    let following = Task { await model.observe() }
    try store.set(false)
    for _ in 0..<200 where model.isEnabled { try await Task.sleep(for: .milliseconds(10)) }
    following.cancel()

    #expect(!model.isEnabled)
  }
}

private final class MemoryPreferences: AutoDownloadPreferences, @unchecked Sendable {
  private var values: [String: String] = [:]
  func getString(_ key: String) throws -> String? { values[key] }
  func putString(_ key: String, _ value: String) throws { values[key] = value }
  func putStrings(_ new: [String: String]) throws { values.merge(new) { _, new in new } }
}
