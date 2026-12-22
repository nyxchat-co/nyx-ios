import NyxDesignSystem
import NyxL10n
import SwiftUI
import UIKit

/// "Camera access needed" over "Allow Camera", for a camera the user has refused. The system asks
/// only once, so the button opens the app's page in Settings.
struct CameraPermissionPrompt: View {
  @Environment(\.nyxTheme) private var theme
  @Environment(\.openURL) private var openURL

  var body: some View {
    VStack(spacing: .ui(12)) {
      Text(L10n.string(.qrPermissionCameraNeeded))
        .nyxTextStyle(QrScanSection.permissionStyle)
        .foregroundStyle(theme.colors.content)
        .multilineTextAlignment(.center)
      GlassButton(L10n.string(.qrPermissionAllowCamera), size: .medium, icon: nil) {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
      }
    }
  }
}

/// The scanner of the transfer and the linked devices: the camera, or the way to allow it.
public struct QrCodeSquare: View {
  private static let height: CGFloat = .ui(360)

  private let camera: QrCameraController
  private let onCode: @MainActor (String) -> Void

  public init(camera: QrCameraController, onCode: @escaping @MainActor (String) -> Void) {
    self.camera = camera
    self.onCode = onCode
  }

  public var body: some View {
    ZStack {
      if camera.isAuthorized {
        QrCameraPreview(camera: camera.camera)
      } else if camera.showsAllowButton {
        CameraPermissionPrompt()
      }
    }
    .frame(maxWidth: .infinity)
    .frame(height: Self.height)
    .clipShape(RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge))
    .onAppear { camera.appeared(onCode: onCode, onPermissionStateChanged: { _ in }) }
    .onDisappear { camera.disappeared() }
  }
}
