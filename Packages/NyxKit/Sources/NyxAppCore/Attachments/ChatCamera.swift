import FeatureCamera
import FeatureChat
import Foundation
import NyxDesignSystem
import NyxDomain
import SwiftUI

/// What a chat does with what its in-app camera hands back: the `ChatViewModel` members that
/// nyx-android's `ChatScreen` hands `PhotoCaptureScreen` (`viewModel::onPhotoCaptured`,
/// `viewModel::onCameraClosed`, `viewModel::newCameraVideo`, `viewModel::onCameraVideoRecorded`,
/// `viewModel::onCameraVideoDiscarded`), and whether the conversation takes videos
/// (`uiState.offersVideo`, the camera's `videoEnabled`).
@MainActor
protocol ChatCameraHandling: AnyObject {
  /// Whether the conversation takes videos, so the camera offers its video mode.
  var offersVideo: Bool { get }
  func onPhotoCaptured(jpeg: Data, rotationDegrees: Int)
  func onCameraClosed()
  func newCameraVideo() async throws -> CameraVideoTarget?
  func onCameraVideoRecorded(sourceUri: String)
  func onCameraVideoDiscarded(sourceUri: String)
}

extension ChatViewModel: ChatCameraHandling {
  var offersVideo: Bool { state.offersVideo }
}

/// The chat's in-app camera (`docs/protocols/attachments.md`, "On the device"): FeatureCamera's
/// `PhotoCaptureScreen`, which the chat draws over itself while `ChatUiState.showCamera`
/// (`ChatScreenSlots.camera`), as nyx-android's `ChatScreen` does. The camera is not a destination
/// of its own: it lives and goes with the chat's entry, and the chat stays on top of the stack
/// while it is up.
///
/// - Each opening takes a camera of its own (`makeCamera`, an `AVCaptureCamera` in the app), as
///   Android's `CameraContent` remembers its CameraX use cases while it is composed; making one
///   sets nothing up, and the screen keeps the first it is given.
/// - The microphone is the app's one grant, the chat mic's (`SystemMicrophonePermission`), and
///   "Allow camera" opens Nyx's page in Settings through it.
/// - What the camera takes goes to the chat's camera members (`actions(for:)`), whose use cases
///   keep it in the app's one `CapturedFrames` and `CameraVideos`, which the app lock empties.
/// - The chat coming back from a screen pushed over it, with the camera up, binds the camera
///   again: the screen let it go as the chat disappeared, as Android composes the screen afresh
///   when the chat comes back.
/// - The app lock closes it: the screen is told the app is locked (`isAppLocked`), stops the
///   camera and a recording under way, whose file is deleted, and closes, as Android's lock takes
///   the screen down with the chat. The lock's navigation to the login then takes the chat away.
@MainActor
struct ChatCamera {
  /// What the camera's screen is drawn with, each time the chat draws it: the camera, whether the
  /// app is locked and whether the conversation takes videos as they are then, and the chat's
  /// camera members.
  struct Inputs {
    /// A camera for the screen, which keeps the first it is given.
    let camera: any CaptureCamera
    let isAppLocked: Bool
    /// The conversation's `offersVideo`.
    let videoEnabled: Bool
    let actions: PhotoCaptureActions
  }

  /// The microphone grant the video mode reads.
  let microphone: any MicrophonePermission
  /// A camera for one opening of the screen.
  let makeCamera: @MainActor () -> any CaptureCamera

  /// What the camera's screen over `chat` is drawn with, told whether the app is locked.
  func inputs(for chat: some ChatCameraHandling, isAppLocked: Bool) -> Inputs {
    Inputs(
      camera: makeCamera(), isAppLocked: isAppLocked, videoEnabled: chat.offersVideo,
      actions: Self.actions(for: chat))
  }

  /// The camera's screen drawn with `inputs`.
  func screen(_ inputs: Inputs) -> AnyView {
    let microphone = microphone
    return AnyView(
      PhotoCaptureScreen(
        camera: inputs.camera, microphone: microphone,
        openSettings: { _ = microphone.openSettings() },
        isAppLocked: inputs.isAppLocked, videoEnabled: inputs.videoEnabled,
        actions: inputs.actions))
  }

  /// What the camera hands back, each to the chat member Android's `ChatScreen` hands it to.
  static func actions(for chat: some ChatCameraHandling) -> PhotoCaptureActions {
    PhotoCaptureActions(
      onCaptured: { jpeg, rotationDegrees in
        chat.onPhotoCaptured(jpeg: jpeg, rotationDegrees: rotationDegrees)
      },
      onClose: { chat.onCameraClosed() },
      newVideoTarget: { try await chat.newCameraVideo() },
      onVideoRecorded: { chat.onCameraVideoRecorded(sourceUri: $0) },
      onVideoDiscarded: { chat.onCameraVideoDiscarded(sourceUri: $0) })
  }
}
