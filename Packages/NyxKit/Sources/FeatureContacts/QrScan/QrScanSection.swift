import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The Scan code tab of the New Contact screen.
///
/// The title and subtitle over the Generate tab's square that shows the "Allow Camera"
/// prompt, the permission denied message, the camera, or an empty frame, and "Processing..." while a
/// code is processed. "Enter a code", with the reason an invite link did not work, is pinned to
/// the bottom above the safe area. The system's camera dialog comes as the tab opens; "Allow
/// Camera" shows only once the system has been asked and the camera is still not allowed.
///
/// The app's modals are the caller's, as Android's `GlobalModalManager` is the app's:
/// - `isAnyModalVisible` says whether the invite or the accept invitation modal is up. Scanning
///   pauses while one is, and resumes once none is, as on Android; the camera stops too, which
///   Android's does not (`QrCameraController`). The tab's own "Add <name>?" stops the camera the
///   same way.
/// - `showInviteModal` is called when the scan flow asks for the invite modal, with the scanned
///   name and what the modal's Invite does with the name the user confirms, which the modal waits
///   for: Android's `showQrScanInviteModal`. A request made while the app is locked waits until it
///   unlocks (`InviteModalRequest`).
/// - `onInviteSent` is called once when the invite has gone out, for the app to say so.
/// - `isAppLocked` stops the camera while the lock screen is up.
///
/// The tab calls the view model's `onAppear()` as it appears, which checks the camera.
public struct QrScanSection: View {
  @Environment(\.nyxTheme) private var theme
  /// The title: Bricolage Grotesque 24 at -1.2.
  static let titleStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(24),
    letterSpacing: .ui(-1.2))
  /// The subtitle, the denied message and "Processing...": Inter 16.
  static let bodyStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(16))
  /// "Camera access needed": Bricolage Grotesque 16.
  static let permissionStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontSize: .ui(16))
  /// The "QR" in the empty frame: Bricolage Grotesque 24.
  static let frameMarkStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontSize: .ui(24))
  /// The empty frame's border width.
  static let frameBorderWidth: CGFloat = 2
  /// The scanner's error line under "Enter a code": Inter 14 in the error colour.
  static let errorLineStyle = NyxTypography.ambient.merging(fontFamily: .inter, fontSize: .ui(14))

  private let viewModel: QrScanViewModel
  private let isAppLocked: Bool
  private let isAnyModalVisible: Bool
  private let showInviteModal: (String, @escaping @MainActor (String) async -> Void) -> Void
  private let onInviteSent: () -> Void
  private let onEnterCode: () -> Void

  @State private var camera: QrCameraController
  @Environment(\.scenePhase) private var scenePhase

  /// - Parameters:
  ///   - camera: the camera the tab scans with, `AVQrCodeCamera` in the app.
  ///   - isAppLocked: whether the lock screen is up.
  ///   - isAnyModalVisible: whether the invite or the accept invitation modal is up.
  ///   - showInviteModal: shows the invite modal for the scanned name; its Invite calls the
  ///     closure it is handed with the name the user confirms.
  ///   - onEnterCode: "Enter a code", which the screen answers with the code entry sheet.
  public init(
    viewModel: QrScanViewModel,
    camera: any QrCodeCamera,
    isAppLocked: Bool,
    isAnyModalVisible: Bool,
    showInviteModal: @escaping (String, @escaping @MainActor (String) async -> Void) -> Void,
    onInviteSent: @escaping () -> Void,
    onEnterCode: @escaping () -> Void
  ) {
    self.viewModel = viewModel
    self.isAppLocked = isAppLocked
    self.isAnyModalVisible = isAnyModalVisible
    self.showInviteModal = showInviteModal
    self.onInviteSent = onInviteSent
    self.onEnterCode = onEnterCode
    _camera = State(initialValue: QrCameraController(camera: camera))
  }

  public var body: some View {
    let state = viewModel.state
    // The Generate tab's rhythm: spacedBy(20), 32 across, 16 above and below. The column scrolls
    // only when a phone turned sideways is too short for it.
    ScrollView {
      VStack(spacing: .ui(20)) {
        VStack(spacing: .ui(12)) {
          centered(L10n.string(.qrScanTitle), style: Self.titleStyle, color: theme.colors.content)
          centered(
            L10n.string(.qrScanSubtitle), style: Self.bodyStyle,
            color: theme.colors.contentSecondary)
        }

        QrSquare {
          frameContent(state)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(
              RoundedRectangle(
                cornerRadius: QrGenerateSection.codeCornerRadius, style: .circular)
            )
            .overlay {
              if state.isCheckingContact { checkingOverlay }
            }
        }

        if state.isProcessingCode {
          centered(
            L10n.string(.qrScanProcessing), style: Self.bodyStyle,
            color: theme.colors.contentSecondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .top)
      .padding(.horizontal, .ui(32))
      .padding(.vertical, .ui(16))
    }
    .scrollBounceBehavior(.basedOnSize)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      enterCode(state)
        .padding(.horizontal, .ui(32))
        .padding(.vertical, .ui(16))
        .frame(maxWidth: .infinity)
    }
    .onAppear { viewModel.onAppear() }
    .onDisappear { viewModel.onScanScreenClosed() }
    .connectingNotice(state.isConnecting)
    .task {
      await camera.askOnOpen { [viewModel] _ in viewModel.checkCameraPermission() }
    }
    .onChange(of: isAnyModalVisible, initial: true) { _, isVisible in
      if isVisible {
        viewModel.pauseScanning()
      } else {
        viewModel.resumeScanning()
      }
    }
    .onChange(of: inviteModalRequest, initial: true) { _, request in
      Self.followInviteModalRequest(
        request, viewModel: viewModel, showInviteModal: showInviteModal)
    }
    .onChange(of: state.connectionFlowComplete) { _, isComplete in
      guard isComplete else { return }
      onInviteSent()
      viewModel.onConnectionFlowAcknowledged()
    }
    .onChange(of: camera.isAuthorized) { viewModel.checkCameraPermission() }
    .onChange(of: cameraConditions, initial: true) { _, conditions in
      camera.update(
        isSceneActive: conditions.isSceneActive, isAppLocked: conditions.isAppLocked,
        isAnyModalVisible: conditions.isAnyModalVisible)
    }
  }

  /// "Enter a code", the one button under the camera, and the reason an invite link did not work.
  private func enterCode(_ state: QrScanUiState) -> some View {
    VStack(spacing: .ui(4)) {
      FlatButton(
        L10n.string(.wordCodeEnter), size: .medium, fillsWidth: true, fitsOneLine: true
      ) {
        viewModel.onErrorDismissed()
        onEnterCode()
      }

      if let error = state.error {
        centered(
          L10n.string(error.messageKey), style: Self.errorLineStyle,
          color: theme.colors.errorText)
      }
    }
    .frame(maxWidth: QrGenerateSection.contentMaxSide)
  }

  private var inviteModalRequest: InviteModalRequest {
    InviteModalRequest(isRequested: viewModel.state.showInviteModal, isAppLocked: isAppLocked)
  }

  /// The tab's answer to a change of the invite modal request or of the lock: when the request
  /// raises the modal now, hands the scanned name to the app's modals, whose Invite completes the
  /// flow, and marks the request handed over, as Android's `LaunchedEffect` does.
  static func followInviteModalRequest(
    _ request: InviteModalRequest, viewModel: QrScanViewModel,
    showInviteModal: (String, @escaping @MainActor (String) async -> Void) -> Void
  ) {
    guard request.raisesModal else { return }
    // The modal stays up, loading, until the invite has been sent or has failed
    showInviteModal(viewModel.state.scannedContactName) { [viewModel] contactName in
      await viewModel.onInviteCompleted(contactName).value
    }
    viewModel.onInviteModalDismissed()
  }

  private var cameraConditions: CameraConditions {
    CameraConditions(
      isSceneActive: scenePhase == .active, isAppLocked: isAppLocked,
      isAnyModalVisible: isAnyModalVisible)
  }

  @ViewBuilder
  private func frameContent(_ state: QrScanUiState) -> some View {
    if state.shouldRequestCameraPermission {
      if camera.showsAllowButton { CameraPermissionPrompt() } else { emptyFrame }
    } else if state.shouldShowPermissionDenied {
      centered(
        L10n.string(.qrScanCameraPermissionDenied), style: Self.bodyStyle,
        color: theme.colors.errorText)
    } else if state.shouldShowCameraPreview {
      cameraPreview
    } else {
      emptyFrame
    }
  }

  /// "QR" is an untranslated acronym and a watermark, not copy.
  private var emptyFrame: some View {
    Text(verbatim: "QR")
      .nyxTextStyle(Self.frameMarkStyle)
      .foregroundStyle(theme.colors.content.copy(alpha: 0.2))
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay {
        RoundedRectangle(cornerRadius: QrGenerateSection.codeCornerRadius, style: .circular)
          .strokeBorder(
            theme.colors.content.copy(alpha: 0.3).color, lineWidth: Self.frameBorderWidth)
      }
      .accessibilityHidden(true)
  }

  /// The camera, filling the square: nyx-android's `QrCameraPreview`. It asks the system for the
  /// camera as it appears, unless the user has allowed it, and shows nothing until the camera is
  /// allowed, as Android's `CameraPreview` does.
  private var cameraPreview: some View {
    ZStack {
      if camera.isAuthorized {
        QrCameraPreview(camera: camera.camera)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .clipped()
    .onAppear {
      camera.appeared(
        onCode: { [viewModel] code in viewModel.onQrCodeScanned(code, intake: .camera) },
        // Granted or not, the view model reads the permission again.
        onPermissionStateChanged: { [viewModel] _ in viewModel.checkCameraPermission() }
      )
    }
    .onDisappear { camera.disappeared() }
  }

  /// A text centred on its lines, `textAlign = TextAlign.Center`.
  /// The square while the code's device is asked about this contact: dimmed, a spinner and the
  /// line under it, over the same rounded shape.
  private var checkingOverlay: some View {
    ZStack {
      RoundedRectangle(cornerRadius: QrGenerateSection.codeCornerRadius, style: .circular)
        .fill(theme.colors.background.copy(alpha: 0.85).color)
      VStack(spacing: .ui(12)) {
        ProgressView()
          .progressViewStyle(.circular)
          .controlSize(.large)
          .tint(theme.colors.content.color)
        PulsingText(
          text: L10n.string(.qrScanCheckingContact), style: Self.bodyStyle,
          color: theme.colors.content)
      }
      .padding(.ui(16))
    }
    .accessibilityElement(children: .combine)
  }

  private func centered(_ text: String, style: NyxTextStyle, color: NyxColor) -> some View {
    Text(text)
      .nyxTextStyle(style)
      .foregroundStyle(color)
      .multilineTextAlignment(.center)
  }
}

/// The scan flow's request for the invite modal and the lock, as one value the tab follows.
///
/// Android's app lock navigates away from the screen, so a modal asked for under the lock shows
/// only once the app is unlocked and the screen is back. iOS's lock screen covers the tab, which
/// stays mounted, so the request is held while the app is locked and raised once it unlocks, if
/// it still stands.
struct InviteModalRequest: Equatable {
  /// Whether the scan flow asks for the invite modal: `QrScanUiState.showInviteModal`.
  let isRequested: Bool
  /// Whether the lock screen is up.
  let isAppLocked: Bool

  /// Whether the modal is raised now: asked for, and the app not locked.
  var raisesModal: Bool { isRequested && !isAppLocked }
}

/// What the camera's running depends on outside the tab, as one value to follow.
private struct CameraConditions: Equatable {
  let isSceneActive: Bool
  let isAppLocked: Bool
  let isAnyModalVisible: Bool
}

/// Centered text whose opacity pulses 1.0 to 0.3 and back, 0.9 s each way, for as long as it shows.
private struct PulsingText: View {
  let text: String
  let style: NyxTextStyle
  let color: NyxColor

  @State private var isDimmed = false

  var body: some View {
    Text(text)
      .nyxTextStyle(style)
      .foregroundStyle(color)
      .multilineTextAlignment(.center)
      .opacity(isDimmed ? 0.3 : 1)
      .onAppear {
        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
          isDimmed = true
        }
      }
  }
}
