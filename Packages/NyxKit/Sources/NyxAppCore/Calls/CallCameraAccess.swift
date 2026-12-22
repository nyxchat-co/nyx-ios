import AVFoundation
import NyxCallProtocol
import NyxDomain
import NyxL10n
import SwiftUI
import UIKit

/// The camera of a call, asked for where it is used, as Android does: the system's question the
/// first time, and after a refusal a dialog that leads to the app's page in Settings.
enum CallCameraAccess {
  /// Whether the camera may be used, asking the system when it has not been asked yet.
  static func granted() async -> Bool {
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized: return true
    case .notDetermined:
      return await OwnSystemUIPresence.shared.during {
        await AVCaptureDevice.requestAccess(for: .video)
      }
    default: return false
    }
  }

  /// `media` without video when the camera is refused: the call goes on with audio only.
  static func allowing(_ media: Set<CallMedia>) async -> Set<CallMedia> {
    guard media.contains(.video), await !granted() else { return media }
    return media.subtracting([.video])
  }
}

extension View {
  /// Says that the camera is off for Nyx, with a way to the app's settings.
  func cameraRefusedAlert(isPresented: Binding<Bool>) -> some View {
    alert(L10n.string(.permissionCameraDeniedTitle), isPresented: isPresented) {
      Button(L10n.string(.callScreenPermissionOpen)) {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
      }
      Button(L10n.string(.buttonCancel), role: .cancel) {}
    } message: {
      Text(L10n.string(.callPermissionCamera))
    }
  }
}
