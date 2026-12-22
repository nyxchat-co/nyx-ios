import NyxDomain
import Observation

/// When the Scan code tab's camera runs, and where its codes go: the lifecycle half of nyx-android's
/// `CameraPreview` composable, whose camera CameraX binds to the screen's lifecycle.
///
/// - The preview asks the system for the camera as it appears, unless the user has allowed it
///   already: Android's `LaunchedEffect` that launches the permission request. The preview appears
///   only once the user has tapped "Allow Camera" or the camera is allowed, so that is the one
///   place the app asks. The answer goes to `onPermissionStateChanged`, as Android's does.
/// - The camera runs only while the preview is on screen, the camera is allowed, the scene is
///   active, the app is not locked and no modal of the app is up (`shouldRun`). Leaving the tab,
///   going to the background, the lock and a modal each stop it.
/// - A code reaches `onCode` only while the camera runs, and only when it is not blank, as
///   Android's preview drops a blank one.
@MainActor
@Observable
public final class QrCameraController {
  /// Whether the user has allowed the camera, as last read or answered.
  public private(set) var isAuthorized: Bool
  /// Whether the camera runs.
  public private(set) var isRunning = false
  /// Whether the system has been asked, or needed no asking, since the screen opened: until then it
  /// shows no "Allow Camera", as the system's dialog may be up.
  public private(set) var hasAsked = false

  @ObservationIgnored public let camera: any QrCodeCamera
  @ObservationIgnored private var isOnScreen = false
  @ObservationIgnored private var isSceneActive = true
  @ObservationIgnored private var isAppLocked = false
  @ObservationIgnored private var isAnyModalVisible = false
  @ObservationIgnored private var onCode: (@MainActor (String) -> Void)?

  public init(camera: any QrCodeCamera) {
    self.camera = camera
    isAuthorized = camera.isAuthorized
  }

  /// Whether the camera runs in these conditions.
  static func shouldRun(
    isOnScreen: Bool,
    isAuthorized: Bool,
    isSceneActive: Bool,
    isAppLocked: Bool,
    isAnyModalVisible: Bool
  ) -> Bool {
    isOnScreen && isAuthorized && isSceneActive && !isAppLocked && !isAnyModalVisible
  }

  /// The tab opened: when the user has not allowed the camera, the system is asked at once, and
  /// its answer goes to `onPermissionStateChanged`. When the user has refused already the system
  /// answers without a dialog, and the tab offers "Allow Camera" as the fallback.
  public func askOnOpen(onPermissionStateChanged: @MainActor (Bool) -> Void) async {
    isAuthorized = camera.isAuthorized
    if !isAuthorized {
      isAuthorized = await camera.requestAccess()
      onPermissionStateChanged(isAuthorized)
    }
    hasAsked = true
    apply()
  }

  /// Whether "Allow Camera" shows: the system has been asked, and asks only once, so the button
  /// opens the app's page in Settings.
  public var showsAllowButton: Bool { hasAsked && !isAuthorized }

  /// The preview is on screen: the camera's codes go to `onCode` from now on. When the camera is
  /// not allowed, the system is asked, and its answer goes to `onPermissionStateChanged`.
  public func appeared(
    onCode: @escaping @MainActor (String) -> Void,
    onPermissionStateChanged: @escaping @MainActor (Bool) -> Void
  ) {
    self.onCode = onCode
    isOnScreen = true
    isAuthorized = camera.isAuthorized
    if isAuthorized {
      hasAsked = true
    } else {
      Task { [self] in
        let isGranted = await camera.requestAccess()
        isAuthorized = isGranted
        hasAsked = true
        onPermissionStateChanged(isGranted)
        apply()
      }
    }
    apply()
  }

  /// The conditions outside the preview changed: the scene's phase, the app lock, the app's
  /// modals. The camera may have been allowed in Settings while the scene was away.
  public func update(isSceneActive: Bool, isAppLocked: Bool, isAnyModalVisible: Bool) {
    if isSceneActive && !self.isSceneActive { isAuthorized = camera.isAuthorized }
    self.isSceneActive = isSceneActive
    self.isAppLocked = isAppLocked
    self.isAnyModalVisible = isAnyModalVisible
    apply()
  }

  /// The preview left the screen: the camera stops.
  public func disappeared() {
    isOnScreen = false
    onCode = nil
    apply()
  }

  /// Starts or stops the camera to match the conditions.
  private func apply() {
    let shouldRun = Self.shouldRun(
      isOnScreen: isOnScreen,
      isAuthorized: isAuthorized,
      isSceneActive: isSceneActive,
      isAppLocked: isAppLocked,
      isAnyModalVisible: isAnyModalVisible
    )
    if shouldRun && !isRunning {
      isRunning = true
      camera.start { [weak self] code in self?.deliver(code) }
    } else if !shouldRun && isRunning {
      isRunning = false
      camera.stop()
    }
  }

  /// Hands `code` on while the camera runs, unless it is blank.
  private func deliver(_ code: String) {
    guard isRunning, !KotlinText.isBlank(code), let onCode else { return }
    onCode(code)
  }
}
