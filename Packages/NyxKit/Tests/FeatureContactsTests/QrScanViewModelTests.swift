import Foundation
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import FeatureContacts
@testable import NyxDomain

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct QrScanViewModelTests {
  let fixture = QrScanFixture()

  @Test("initial state shows camera permission not requested")
  func initialStateRequestsPermission() async {
    fixture.checkCameraHardware.stub(.success(hasCameraHardware: true))
    fixture.getCameraPermissionState.stub(.success(permissionState: .notRequested))

    let viewModel = await fixture.appearedViewModel()

    let state = viewModel.state
    #expect(state.shouldRequestCameraPermission)
    #expect(!state.shouldShowCameraPreview)
    #expect(fixture.getCameraPermissionState.calls.count == 1)
  }

  @Test("invalid QR code scanned shows error")
  func invalidCodeShowsError() async {
    fixture.getCameraPermissionState.stub(.success(permissionState: .granted))
    fixture.validateConnectionCode.stub(.success(isValid: false))
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned("invalid_code", intake: .camera)
    await fixture.settle(viewModel)

    let state = viewModel.state
    #expect(state.scannedCode == "invalid_code")
    #expect(!state.isValidCode)
    #expect(state.isScanning)
    #expect(state.error == .invalidFormat)
    #expect(fixture.validateConnectionCode.calls == ["invalid_code"])
  }

  @Test("error dismissed clears error message")
  func errorDismissedClearsMessage() async {
    fixture.checkCameraHardware.stub(.success(hasCameraHardware: true))
    fixture.getCameraPermissionState.stub(.error(.permissionCheckFailed))
    let viewModel = await fixture.appearedViewModel()
    #expect(viewModel.state.error == .permissionCheckFailed)

    viewModel.onErrorDismissed()

    #expect(viewModel.state.error == nil)
  }

  // MARK: Pairwise DID for the contact

  @Test("scanning a valid code generates a pairwise DID routed through the mediator")
  func validCodeGeneratesPairwiseDid() async {
    // Given the socket down, so the flow stops right after the DID is generated
    fixture.stubScanReady()
    fixture.socket.connected = false
    fixture.connectionWait.network.setStatus(.noConnection)
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    let viewModel = await fixture.appearedViewModel()

    // When
    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.giveUpWaiting()
    await fixture.settle(viewModel)

    // Then
    #expect(
      fixture.generatedDids == [
        .generateDID(
          serviceEndpoint: QrScanFixture.mediatorOrigin, routingKeys: [QrScanFixture.mediatorDid])
      ])
    let state = viewModel.state
    #expect(state.myDidForContact == QrScanFixture.myPairwiseDid)
    #expect(state.error == .noInternet)
    #expect(fixture.sentAuths.isEmpty)
  }

  @Test("a scan that ends with no chat gives up the DID it made, so a mailbox is closed")
  func endedScanDiscardsItsDid() async {
    fixture.stubScanReady()
    fixture.socket.connected = false
    fixture.connectionWait.network.setStatus(.noConnection)
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.giveUpWaiting()
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == .noInternet)
    #expect(fixture.discards.withLock { $0 } == [QrScanFixture.myPairwiseDid])
  }

  @Test("scanning with no mediator origin configured generates no DID and reports it")
  func noOriginGeneratesNoDid() async {
    // Given a build with no mediator URL
    fixture.stubScanReady()
    fixture.mediatorEndpoint.endpoint = nil
    let viewModel = await fixture.appearedViewModel()

    // When
    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    // Then
    #expect(fixture.generatedDids.isEmpty)
    let state = viewModel.state
    #expect(state.error == .didGenerationFailed)
    #expect(state.myDidForContact == nil)
    #expect(fixture.sentAuths.isEmpty)
  }

  @Test("a failed DID generation reports the error and sends nothing")
  func failedDidGenerationSendsNothing() async {
    fixture.stubScanReady()
    fixture.navia.stub {
      $0.generateDID = { _, _ in .error(AppError.cryptoError(message: "navia unavailable")) }
    }
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    let state = viewModel.state
    #expect(state.myDidForContact == nil)
    #expect(state.error == .didGenerationFailed)
    #expect(fixture.sentAuths.isEmpty)
  }

  @Test("no DID is created without a server DID")
  func noDidWithoutServerDid() async {
    fixture.stubScanReady()
    fixture.getServerDid.stub(nil)
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == .serverDidUnavailable)
    #expect(fixture.generatedDids.isEmpty)
  }

  // MARK: PENDING row before the INVITE

  @Test(
    "the scan keeps how the code was read, whatever the intake",
    arguments: [ScanIntake.camera, .link])
  func scanKeepsTheIntake(intake: ScanIntake) async {
    fixture.invites.stub { $0.sendInviteMessage = { _, _, _, _, _ in .success("invite-id") } }
    let viewModel = await fixture.scanThroughAuth(intake: intake)

    viewModel.onInviteCompleted("Bojana")
    await fixture.settle(viewModel)

    #expect(
      fixture.verification.calls.contains(
        .recordScan(
          conversationId: "pending-1", intake: intake, nonce: "9f86d081884c7d659a2feaa0c55ad015")))
    #expect(
      fixture.sentInvites == [
        .sendInviteMessage(
          myDid: QrScanFixture.myPairwiseDid, contactDid: "did:peer:2.EzScannedContact",
          nonce: "9f86d081884c7d659a2feaa0c55ad015", contactName: "Sara",
          keys: QrScanFixture.scannedKeys)
      ])
  }

  @Test("the PENDING conversation is created before the INVITE is sent")
  func pendingRowBeforeInvite() async {
    // Given: an accept can only be matched to a row that already exists
    let order = OSAllocatedUnfairLock<[String]>(initialState: [])
    fixture.messages.stub {
      $0.createConversation = { conversation in
        order.withLock { $0.append("create") }
        return conversation
      }
    }
    fixture.invites.stub {
      $0.sendInviteMessage = { _, _, _, _, _ in
        order.withLock { $0.append("invite") }
        return .success("invite-id")
      }
    }
    let viewModel = await fixture.scanThroughAuth()

    // When
    viewModel.onInviteCompleted("Bojana sa posla")
    await fixture.settle(viewModel)

    // Then
    #expect(order.withLock { $0 } == ["create", "invite"])
    #expect(
      fixture.sentInvites == [
        .sendInviteMessage(
          myDid: QrScanFixture.myPairwiseDid, contactDid: "did:peer:2.EzScannedContact",
          nonce: "9f86d081884c7d659a2feaa0c55ad015", contactName: "Sara",
          keys: QrScanFixture.scannedKeys)
      ])
    let rows = fixture.createdConversations
    #expect(rows.count == 1)
    let row = rows.first
    #expect(row?.type == .direct)
    #expect(row?.status == .pending)
    #expect(
      row?.participants.filter(\.isCurrentUser).map(\.userId) == [QrScanFixture.myPairwiseDid])
    #expect(
      row?.participants.filter { !$0.isCurrentUser }.map(\.userId) == [
        "did:peer:2.EzScannedContact"
      ])
    #expect(viewModel.state.connectionFlowComplete)
    #expect(fixture.deletedConversationIds.isEmpty)
  }

  @Test("a failed INVITE removes its PENDING conversation and reports the error")
  func failedInviteRemovesPendingRow() async {
    fixture.invites.stub {
      $0.sendInviteMessage = { _, _, _, _, _ in
        .failure(IllegalStateException(message: "socket closed"))
      }
    }
    let viewModel = await fixture.scanThroughAuth()

    viewModel.onInviteCompleted("Bojana sa posla")
    await fixture.settle(viewModel)

    // Then: nothing will ever answer that row, so it goes
    let rows = fixture.createdConversations
    #expect(rows.count == 1)
    #expect(fixture.deletedConversationIds == rows.map(\.id))
    // Fixed text: the error's message never reaches the UI
    #expect(viewModel.state.error == .invitationSendFailed)
    #expect(!viewModel.state.connectionFlowComplete)
  }

  @Test("an INVITE written but not confirmed keeps its PENDING conversation and ends the flow")
  func unconfirmedInviteKeepsPendingRow() async {
    fixture.invites.stub {
      $0.sendInviteMessage = { _, _, _, _, _ in
        .failure(SendUnconfirmedError(reason: "The mediator did not answer in time"))
      }
    }
    let viewModel = await fixture.scanThroughAuth()

    viewModel.onInviteCompleted("Bojana sa posla")
    await fixture.settle(viewModel)

    // Then: the inviter may already have the INVITE and accept it, so the row it will match stays,
    // and the flow ends like a sent invite
    #expect(fixture.createdConversations.count == 1)
    #expect(fixture.deletedConversationIds.isEmpty)
    #expect(viewModel.state.error == nil)
    #expect(viewModel.state.connectionFlowComplete)
    #expect(!viewModel.state.showInviteModal)
    #expect(viewModel.state.scannedContactName.isEmpty)
    #expect(fixture.errorHandler.errors.isEmpty)
  }

  @Test("no INVITE is sent when the PENDING conversation cannot be created")
  func noInviteWithoutPendingRow() async {
    let sink = RecordingLogSink()
    fixture.stubScanReady()
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub { $0.sendAuthMessage = { _, _ in .success("auth-id") } }
    fixture.messages.stub {
      $0.createConversation = { _ in throw IllegalStateException(message: "disk full") }
    }
    let viewModel = await fixture.appearedViewModel(logSink: sink)
    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    viewModel.onInviteCompleted("Bojana sa posla")
    await fixture.settle(viewModel)

    #expect(fixture.sentInvites.isEmpty)
    #expect(fixture.deletedConversationIds.isEmpty)
    // Fixed text: the error's message never reaches the UI
    #expect(viewModel.state.error == .conversationCreateFailed)
    #expect(!viewModel.state.connectionFlowComplete)
    // and the log carries the error's type only
    #expect(
      sink.messages(at: .error) == [
        "[SENDER] Failed to create PENDING conversation: IllegalStateException"
      ])
  }

  @Test("a failed AUTH reports fixed text, never the failure's text")
  func failedAuthNeverQuotesTheFailure() async {
    // Given the AUTH fails with text naming a DID
    fixture.stubScanReady()
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub {
      $0.sendAuthMessage = { _, _ in
        .failure(IllegalStateException(message: "AUTH refused for did:peer:2.EzPairwise"))
      }
    }
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == .authSendFailed)
  }

  @Test("a cancellation during the flow sets no error and frees the code")
  func cancellationFreesTheCode() async {
    // Given the AUTH send is cancelled, inside the parse step's work
    fixture.stubScanReady()
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub { $0.sendAuthMessage = { _, _ in .failure(CancellationError()) } }
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    // The cancellation is not reported as a parse failure
    #expect(viewModel.state.error == nil)
    // and the code can be taken again once the cooldown has passed
    fixture.wallClock.advance(by: .milliseconds(3_001))
    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)
    #expect(fixture.sentAuths.count == 2)
  }

  @Test("a cancellation while generating the DID sets no error")
  func cancellationWhileGeneratingTheDid() async {
    fixture.stubScanReady()
    fixture.navia.stub {
      $0.generateDID = { _, _ in
        .error(AppError.cryptoError(message: "screen left", cause: CancellationError()))
      }
    }
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == nil)
    #expect(fixture.sentAuths.isEmpty)
  }

  @Test("a server DID read that throws reports the DID as unavailable, not a parse failure")
  func serverDidReadThatThrows() async {
    // Given the preferences behind the server DID fail, e.g. a Keychain error naming an item
    let sink = RecordingLogSink()
    fixture.stubScanReady()
    fixture.getServerDid.stub(
      throwing: IllegalStateException(message: "Keychain failure for item nyx-prefs-key"))
    let viewModel = await fixture.appearedViewModel(logSink: sink)

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    // It is not the payload that failed
    #expect(viewModel.state.error == .serverDidUnavailable)
    #expect(!viewModel.state.isProcessingCode)
    #expect(fixture.generatedDids.isEmpty)
    // and the log carries the error's type only
    #expect(
      sink.messages(at: .error) == ["[SENDER] Server DID could not be read: IllegalStateException"]
    )
  }

  @Test("a cancellation while reading the server DID sets no error")
  func cancellationWhileReadingTheServerDid() async {
    fixture.stubScanReady()
    fixture.getServerDid.stub(throwing: CancellationError())
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == nil)
    #expect(fixture.generatedDids.isEmpty)
  }

  @Test("a profile read that throws reports no profile and stops sending the invite")
  func profileReadThatThrows() async {
    // Given the AUTH went out, then the preferences behind the profile fail
    let sink = RecordingLogSink()
    fixture.stubScanReady()
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub { $0.sendAuthMessage = { _, _ in .success("auth-id") } }
    fixture.getUserProfile.stub(
      throwing: IllegalStateException(message: "Keychain failure for item nyx-prefs-key"))
    let viewModel = await fixture.appearedViewModel(logSink: sink)

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    let state = viewModel.state
    #expect(state.error == .noProfile)
    #expect(!state.isSendingInvite)
    #expect(!state.showInviteModal)
    #expect(
      sink.messages(at: .error) == ["[SENDER] Profile could not be read: IllegalStateException"])
  }

  @Test("a cancellation while reading the profile sets no error")
  func cancellationWhileReadingTheProfile() async {
    fixture.stubScanReady()
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub { $0.sendAuthMessage = { _, _ in .success("auth-id") } }
    fixture.getUserProfile.stub(throwing: CancellationError())
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == nil)
    #expect(!viewModel.state.showInviteModal)
    #expect(!viewModel.state.isSendingInvite)
  }

  @Test(
    "a profile that cannot be read when the invite is completed reports no profile and sends nothing"
  )
  func profileUnreadableWhenTheInviteIsCompleted() async {
    // Given a flow through AUTH, then a Keychain failure on the second profile read
    let viewModel = await fixture.scanThroughAuth()
    fixture.getUserProfile.stub(
      throwing: IllegalStateException(message: "Keychain failure for item nyx-prefs-key"))

    viewModel.onInviteCompleted("Bojana sa posla")
    await fixture.settle(viewModel)

    // The flow stops before anything is written or sent, with a typed error
    #expect(viewModel.state.error == .noProfile)
    #expect(!viewModel.state.connectionFlowComplete)
    #expect(fixture.createdConversations.isEmpty)
    #expect(fixture.sentInvites.isEmpty)
  }

  @Test("the same code is taken again once its flow has ended")
  func sameCodeAgainAfterTheFlowEnded() async {
    // Given a scanned code whose flow ended in an error
    fixture.stubScanReady()
    fixture.navia.stub {
      $0.generateDID = { _, _ in .error(AppError.cryptoError(message: "navia unavailable")) }
    }
    let viewModel = await fixture.appearedViewModel()
    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    // When the user points the camera at it again after the cooldown
    fixture.wallClock.advance(by: .milliseconds(3_001))
    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    // Then it runs again
    #expect(fixture.generatedDids.count == 2)
  }
}
