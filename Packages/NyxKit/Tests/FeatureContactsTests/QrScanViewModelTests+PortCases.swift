import Foundation
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import FeatureContacts
@testable import NyxDomain

/// The tests of `QrScanViewModelTests` on the port's own cases.
extension QrScanViewModelTests {
  // MARK: The port's own cases

  @Test("nothing runs until the tab appears")
  func nothingRunsBeforeAppearing() async {
    let viewModel = fixture.makeViewModel()
    await Task.yield()

    #expect(viewModel.runningJobCount == 0)
    #expect(fixture.checkCameraHardware.calls.isEmpty)
  }

  @Test("a second appearance checks the camera once")
  func appearsOnce() async {
    let viewModel = await fixture.appearedViewModel()

    viewModel.onAppear()
    await fixture.settle(viewModel)

    #expect(fixture.checkCameraHardware.calls.count == 1)
  }

  @Test("a granted permission marks scanning without starting the repository's scan")
  func grantedPermissionMarksScanning() async {
    let viewModel = await fixture.appearedViewModel()

    let state = viewModel.state
    #expect(state.isScanning)
    #expect(state.shouldShowCameraPreview)
    #expect(!state.isLoading)
    #expect(fixture.startQrScanning.calls.isEmpty)
  }

  @Test("without a camera the tab says so and reads no permission")
  func noCameraHardware() async {
    fixture.checkCameraHardware.stub(.success(hasCameraHardware: false))

    let viewModel = await fixture.appearedViewModel()

    #expect(viewModel.state.shouldShowNoCameraMessage)
    #expect(viewModel.state.error == .noCamera)
    #expect(fixture.getCameraPermissionState.calls.isEmpty)
  }

  @Test("a failed hardware check counts as no camera")
  func failedHardwareCheck() async {
    fixture.checkCameraHardware.stub(.error(.hardwareCheckFailed))

    let viewModel = await fixture.appearedViewModel()

    #expect(!viewModel.state.hasCameraHardware)
    #expect(viewModel.state.error == .cameraCheckFailed)
  }

  @Test("Allow Camera shows the camera preview, which asks the system")
  func allowCameraShowsPreview() async {
    fixture.getCameraPermissionState.stub(.success(permissionState: .denied))
    let viewModel = await fixture.appearedViewModel()
    #expect(viewModel.state.shouldRequestCameraPermission)

    viewModel.onCameraPermissionRequested()

    #expect(!viewModel.state.shouldRequestCameraPermission)
    #expect(viewModel.state.shouldShowCameraPreview)
  }

  @Test("the permission is read again once the system has answered")
  func permissionReadAgain() async {
    fixture.getCameraPermissionState.stub(.success(permissionState: .notRequested))
    let viewModel = await fixture.appearedViewModel()
    fixture.getCameraPermissionState.stub(.success(permissionState: .granted))

    viewModel.checkCameraPermission()
    await fixture.settle(viewModel)

    #expect(viewModel.state.cameraPermissionState == .granted)
    #expect(viewModel.state.isScanning)
  }

  @Test("a valid code stops scanning and asks for the invite modal with the scanned name")
  func validCodeAsksForInviteModal() async {
    let viewModel = await fixture.scanThroughAuth()

    let state = viewModel.state
    #expect(!state.isScanning)
    #expect(fixture.stopQrScanning.calls.count == 1)
    #expect(fixture.startQrScanning.calls.isEmpty)
    #expect(state.showInviteModal)
    #expect(state.scannedContactName == "Bojana")
    #expect(
      state.scannedQrData
        == ScannedQrData(
          did: "did:peer:2.EzScannedContact", nonce: "9f86d081884c7d659a2feaa0c55ad015",
          name: "Bojana", keys: QrScanFixture.scannedKeys, intake: .camera))
    #expect(
      fixture.sentAuths == [
        .sendAuthMessage(
          myDid: QrScanFixture.myPairwiseDid, contactDid: "did:peer:2.EzScannedContact")
      ])

    viewModel.onInviteModalDismissed()

    #expect(!viewModel.state.showInviteModal)
    #expect(viewModel.state.scannedContactName == "")
  }

  @Test("a second code within the cooldown is not taken")
  func cooldownDropsSecondCode() async {
    fixture.validateConnectionCode.stub(.success(isValid: false))
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned("first", intake: .camera)
    viewModel.onQrCodeScanned("second", intake: .camera)
    await fixture.settle(viewModel)

    #expect(fixture.validateConnectionCode.calls == ["first"])
    #expect(viewModel.state.lastScannedTime == QrScanFixture.now)
  }

  @Test("a code that passes validation but does not parse reports fixed text, never the payload")
  func payloadWithoutNonce() async {
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(#"{"did":"did:peer:2.Ez","name":"Bojana"}"#, intake: .camera)
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == .parseFailed)
    #expect(!viewModel.state.isProcessingCode)
    #expect(fixture.generatedDids.isEmpty)
  }

  @Test("a failed validation says so and keeps scanning")
  func failedValidation() async {
    fixture.validateConnectionCode.stub(.error(.validationFailed))
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned("code", intake: .camera)
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == .validationFailed)
    #expect(!viewModel.state.isProcessingCode)
    #expect(viewModel.state.isScanning)
  }

  @Test("a failed AUTH reports the error and asks for no modal")
  func failedAuth() async {
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub {
      $0.sendAuthMessage = { _, _ in .failure(KotlinException("timeout")) }
    }
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == .authSendFailed)
    #expect(!viewModel.state.isSendingAuth)
    #expect(!viewModel.state.showInviteModal)
  }

  @Test("a valid code that ends in an error brings the camera back")
  func cameraResumesAfterAnError() async {
    fixture.invites.stub {
      $0.sendAuthMessage = { _, _ in .failure(KotlinException("timeout")) }
    }
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.stubScanReady()
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == .authSendFailed)
    #expect(fixture.stopQrScanning.calls.count == 1)
    #expect(fixture.startQrScanning.calls.count == 1)
    #expect(viewModel.state.isScanning)
  }

  @Test("a new scan clears the last attempt's error")
  func newScanClearsTheLastError() async {
    fixture.stubScanReady()
    fixture.validateConnectionCode.stub(.success(isValid: false))
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub { $0.sendAuthMessage = { _, _ in .success("auth-id") } }
    let viewModel = await fixture.appearedViewModel()
    viewModel.onQrCodeScanned("bad", intake: .camera)
    await fixture.settle(viewModel)
    #expect(viewModel.state.error == .invalidFormat)

    fixture.validateConnectionCode.stub(.success(isValid: true))
    fixture.wallClock.advance(by: .milliseconds(viewModel.state.scanCooldownMs))
    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == nil)
    #expect(viewModel.state.showInviteModal)
  }

  @Test("a new scan keeps the error about what the device lacks")
  func newScanKeepsDeviceErrors() async {
    fixture.stubScanReady()
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub { $0.sendAuthMessage = { _, _ in .success("auth-id") } }
    fixture.getCameraPermissionState.stub(.error(.permissionCheckFailed))
    let viewModel = await fixture.appearedViewModel()
    #expect(viewModel.state.error == .permissionCheckFailed)

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == .permissionCheckFailed)
    #expect(viewModel.state.showInviteModal)
  }

  @Test("the invite job ends once the invite is sent, and the tab acknowledges it")
  func inviteJobEndsWhenSent() async {
    fixture.invites.stub { $0.sendInviteMessage = { _, _, _, _, _ in .success("invite-id") } }
    let viewModel = await fixture.scanThroughAuth()

    await viewModel.onInviteCompleted("Bojana").value

    #expect(viewModel.state.connectionFlowComplete)
    viewModel.onConnectionFlowAcknowledged()
    #expect(!viewModel.state.connectionFlowComplete)
  }

  @Test("a cancelled DID generation ends the flow with no error and nothing sent")
  func cancelledDidGeneration() async {
    fixture.navia.stub {
      $0.generateDID = { _, _ in
        .error(AppError.cryptoError(message: "cancelled", cause: CancellationError()))
      }
    }
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == nil)
    #expect(viewModel.state.myDidForContact == nil)
    #expect(!viewModel.state.isProcessingCode)
    #expect(fixture.sentAuths.isEmpty)
    #expect(fixture.errorHandler.errors.isEmpty)
  }

  @Test("a cancelled AUTH ends the flow with no error and no modal")
  func cancelledAuth() async {
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub { $0.sendAuthMessage = { _, _ in .failure(CancellationError()) } }
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == nil)
    #expect(!viewModel.state.showInviteModal)
    #expect(!viewModel.state.isSendingAuth)
    #expect(!viewModel.state.isSendingInvite)
    #expect(fixture.errorHandler.errors.isEmpty)
  }

  @Test("a cancelled profile read before the invite modal leaves no invite in flight")
  func cancelledProfileRead() async {
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub { $0.sendAuthMessage = { _, _ in .success("auth-id") } }
    fixture.getUserProfile.stub(throwing: CancellationError())
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(fixture.getUserProfile.callCount == 1)
    #expect(!viewModel.state.isSendingInvite)
    #expect(!viewModel.state.isSendingAuth)
    #expect(!viewModel.state.showInviteModal)
    #expect(viewModel.state.error == nil)
    #expect(fixture.errorHandler.errors.isEmpty)
  }

  @Test("the same code re-scanned after the cooldown during a slow AUTH starts no second flow")
  func sameCodeDuringSlowAuth() async {
    let auth = TestGate()
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub {
      $0.sendAuthMessage = { _, _ in
        try? await auth.wait()
        return .success("auth-id")
      }
    }
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    #expect(await waitUntil { fixture.sentAuths.count == 1 })
    // Android's guard is gone once the code is parsed.
    #expect(!viewModel.state.isProcessingCode)
    #expect(viewModel.state.isSendingAuth)

    fixture.wallClock.advance(by: .seconds(3))
    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)

    #expect(viewModel.state.lastScannedTime == QrScanFixture.now)
    #expect(fixture.validateConnectionCode.calls == [QrScanFixture.scannedQr])

    auth.open()
    await fixture.settle(viewModel)

    #expect(viewModel.state.showInviteModal)
    #expect(fixture.generatedDids.count == 1)
    #expect(fixture.sentAuths.count == 1)
    #expect(fixture.validateConnectionCode.calls == [QrScanFixture.scannedQr])

    // Once the flow has ended, the same code is taken again after the cooldown, as on Android.
    viewModel.onInviteModalDismissed()
    fixture.wallClock.advance(by: .seconds(3))
    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(
      fixture.validateConnectionCode.calls == [QrScanFixture.scannedQr, QrScanFixture.scannedQr])
    #expect(fixture.sentAuths.count == 2)
  }

  @Test("a different code after the cooldown during a slow AUTH starts its flow, as on Android")
  func differentCodeDuringSlowAuth() async {
    let auth = TestGate()
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub {
      $0.sendAuthMessage = { _, _ in
        try? await auth.wait()
        return .success("auth-id")
      }
    }
    let other = #"{"did":"did:peer:2.EzOther","name":"Ana"}"#
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    #expect(await waitUntil { fixture.sentAuths.count == 1 })

    fixture.wallClock.advance(by: .seconds(3))
    viewModel.onQrCodeScanned(other, intake: .camera)
    #expect(await waitUntil { viewModel.state.error != nil })

    #expect(fixture.validateConnectionCode.calls == [QrScanFixture.scannedQr, other])
    #expect(viewModel.state.error == .parseFailed)
    #expect(viewModel.state.lastScannedTime == QrScanFixture.now + 3_000)

    // The first code's flow is still running, so it is not taken again.
    fixture.wallClock.advance(by: .seconds(3))
    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    #expect(fixture.validateConnectionCode.calls == [QrScanFixture.scannedQr, other])

    auth.open()
    await fixture.settle(viewModel)
    #expect(viewModel.state.showInviteModal)
    #expect(fixture.sentAuths.count == 1)
  }

  @Test("a cancelled INVITE keeps its PENDING conversation and reports nothing")
  func cancelledInvite() async {
    fixture.invites.stub {
      $0.sendInviteMessage = { _, _, _, _, _ in .failure(CancellationError()) }
    }
    let viewModel = await fixture.scanThroughAuth()

    viewModel.onInviteCompleted("Bojana sa posla")
    await fixture.settle(viewModel)

    // The INVITE may have left, so its row stays, as on Android.
    #expect(fixture.createdConversations.count == 1)
    #expect(fixture.deletedConversationIds.isEmpty)
    #expect(viewModel.state.error == nil)
    #expect(!viewModel.state.connectionFlowComplete)
    #expect(fixture.errorHandler.errors.isEmpty)
  }

  @Test("pausing and resuming follow the modals, resuming only with the preview on screen")
  func pauseAndResume() async {
    let viewModel = await fixture.appearedViewModel()

    viewModel.pauseScanning()
    await fixture.settle(viewModel)
    #expect(!viewModel.state.isScanning)

    viewModel.resumeScanning()
    await fixture.settle(viewModel)
    #expect(viewModel.state.isScanning)
    #expect(fixture.startQrScanning.calls.count == 1)

    fixture.getCameraPermissionState.stub(.success(permissionState: .notRequested))
    viewModel.checkCameraPermission()
    await fixture.settle(viewModel)
    viewModel.resumeScanning()
    await fixture.settle(viewModel)
    #expect(fixture.startQrScanning.calls.count == 1)
  }

  @Test("the scan flow's logs carry no DID, nonce or name")
  func logsCarryNoIdentifiers() async {
    let sink = RecordingLogSink()
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub {
      $0.sendAuthMessage = { _, _ in .success("auth-id") }
      $0.sendInviteMessage = { _, _, _, _, _ in .success("invite-id") }
    }
    let viewModel = await fixture.appearedViewModel(logSink: sink)

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)
    viewModel.onInviteCompleted("Bojana sa posla")
    await fixture.settle(viewModel)

    #expect(viewModel.state.connectionFlowComplete)
    #expect(!sink.messages.isEmpty)
    for secret in [
      "did:peer", "9f86d081884c7d659a2feaa0c55ad015", "Bojana", "Sara", "pending-1",
    ] {
      #expect(sink.messages.allSatisfy { !$0.contains(secret) })
    }
  }

  @Test("the tab's sections follow the camera and its permission")
  func derivedSections() {
    var state = QrScanUiState(hasCameraHardware: true, cameraPermissionState: .notRequested)
    #expect(state.shouldRequestCameraPermission)
    #expect(!state.shouldShowCameraPreview)

    state.hasRequestedPermission = true
    #expect(!state.shouldRequestCameraPermission)
    #expect(state.shouldShowCameraPreview)

    state.hasRequestedPermission = false
    state.cameraPermissionState = .permanentlyDenied
    #expect(state.shouldShowPermissionDenied)
    #expect(!state.shouldRequestCameraPermission)

    state.hasCameraHardware = false
    #expect(state.shouldShowNoCameraMessage)
    #expect(!state.shouldShowPermissionDenied)
    #expect(!state.shouldShowCameraPreview)
  }
}
