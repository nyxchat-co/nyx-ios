import Foundation
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import FeatureContacts
@testable import NyxDomain

/// Android's `IllegalStateException`, which the log names by its type.
struct IllegalStateException: Error {
  let message: String
}

@MainActor
final class NoticeCount {
  var count = 0
}

/// The job that follows the pending-invite store for the question, ended with the test.
@MainActor
final class ConfirmationRun {
  nonisolated(unsafe) private var task: Task<Void, Never>?

  func follow(_ confirmation: InviteLinkConfirmation) {
    task = Task { await confirmation.observe() }
  }

  deinit { task?.cancel() }
}

/// What a `QrScanViewModel` takes, as nyx-android's test sets it up: the mediator connection up,
/// a camera, and the use cases its cases stub. The QR use cases are stubbed directly, as Android
/// mocks them; the invite and conversation use cases are the real ones over the shared fakes.
@MainActor
struct QrScanFixture {
  nonisolated static let mediatorDid = "did:peer:2.EzMediator"
  nonisolated static let mediatorOrigin = "https://mediator.example.org"
  nonisolated static let scannedQr =
    #"{"did":"did:peer:2.EzScannedContact","nonce":"9f86d081884c7d659a2feaa0c55ad015","name":"Bojana","rk":\#(scannedKeys.encoded().compactText)}"#
  /// The keys `scannedQr` carries as `rk`: the ML-KEM key stays with the mediator, and the code
  /// carries its SHA-256.
  nonisolated static let scannedKeys = PeerBundle(
    ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
    kem: Data(repeating: 3, count: 1184), caps: 0
  ).inviteKeys()
  nonisolated static let myPairwiseDid = "did:peer:2.EzPairwise"
  nonisolated static let now: Int64 = 1_700_000_000_000

  /// The wall clock the view model reads, at `now` until a test moves it.
  let wallClock = ManualClock(wallMillis: now)
  let socket = FakeWebSocketRepository(connected: true)
  /// The wait for the connection: its clock, the network, the privacy level and the lock.
  let connectionWait = InviteConnectionRig()
  let checkCameraHardware = StubUseCase<Void, CheckCameraHardwareUseCase.Result>(
    .success(hasCameraHardware: true))
  let getCameraPermissionState = StubUseCase<Void, GetCameraPermissionStateUseCase.Result>(
    .success(permissionState: .granted))
  let requestCameraPermission = StubUseCase<Void, RequestCameraPermissionUseCase.Result>(
    .success(permissionState: .granted))
  let startQrScanning = StubUseCase<Void, StartQrScanningUseCase.Result>(
    .success(scanResults: AsyncStream { $0.finish() }))
  let stopQrScanning = StubUseCase<Void, StopQrScanningUseCase.Result>(.success)
  let validateConnectionCode = StubUseCase<String, ValidateConnectionCodeUseCase.Result>(
    .success(isValid: true))
  let getUserProfile = StubNoParamsUseCase(
    GetUserProfileUseCase.Result.success(
      User(displayName: "Sara", avatar: nil, biometricsEnabled: false)))
  let getServerDid = StubNoParamsUseCase<String?>("did:peer:2.EzServerDid")
  let invites = FakeInviteRepository()
  let verification = FakeContactVerificationRepository()
  let navia = FakeNaviaRepository()
  let messages = FakeMessageRepository()
  let groups = FakeGroupRepository()
  let pendingInvites = PendingInviteStore()
  let unpaidCodes = UnpaidCodeStore()
  /// The DIDs the scan gave up because it ended with no chat.
  let discards = OSAllocatedUnfairLock(initialState: [String]())
  /// How many times the app said "invalid link".
  let invalidNotices = NoticeCount()
  /// The job that follows the store for the question, ended with the fixture.
  let confirmationRun = ConfirmationRun()
  let linkConfirmation: InviteLinkConfirmation
  /// The contact-exists modals the scan asked for: the chat, the name and whether "verified in
  /// person" was offered.
  let recognised = OSAllocatedUnfairLock(initialState: [(String, String, Bool)]())
  /// The "verified in person" closure of the last such modal.
  let verifyInPerson = OSAllocatedUnfairLock<(@MainActor () async -> Void)?>(initialState: nil)
  let errorHandler = RecordingErrorHandler()
  /// The service endpoint of the DID the view model mints: the build's mediator origin.
  let mediatorEndpoint = FakeMediatorEndpointRepository(endpoint: QrScanFixture.mediatorOrigin)

  /// The app's one "Add <name>?" question, over the store and the test's clock.
  init() {
    let notices = invalidNotices
    let clock = wallClock
    linkConfirmation = InviteLinkConfirmation(
      pendingInvites: pendingInvites, reportInvalid: { notices.count += 1 },
      currentTimeMillis: { clock.currentTimeMillis })
  }

  /// A view model over the fakes, not yet on screen.
  func makeViewModel(
    canSendFrom: (@Sendable (String) async -> Bool)? = nil, codeRelay: (any CodeRelay)? = nil
  ) -> QrScanViewModel {
    QrScanViewModel(
      checkCameraHardwareUseCase: checkCameraHardware,
      getCameraPermissionStateUseCase: getCameraPermissionState,
      requestCameraPermissionUseCase: requestCameraPermission,
      startQrScanningUseCase: startQrScanning,
      stopQrScanningUseCase: stopQrScanning,
      validateConnectionCodeUseCase: validateConnectionCode,
      sendAuthMessageUseCase: SendAuthMessageUseCase(inviteRepository: invites),
      sendInviteMessageUseCase: SendInviteMessageUseCase(inviteRepository: invites),
      takeInviteCodeUseCase: TakeInviteCodeUseCase(inviteRepository: invites),
      wordCode: WordCode(words: Bip39Wordlist.english),
      unpaidCodes: unpaidCodes,
      generatePairwiseDidUseCase: GeneratePairwiseDidUseCase(naviaRepository: navia),
      getUserProfileUseCase: getUserProfile,
      observeWebSocketConnectionUseCase: ObserveWebSocketConnectionUseCase(
        webSocketRepository: socket),
      awaitInviteConnection: connectionWait.useCase(over: socket),
      getServerDidUseCase: getServerDid,
      createConversationUseCase: CreateConversationUseCase(messageRepository: messages),
      deleteConversationUseCase: DeleteConversationUseCase(
        messageRepository: messages, groupRepository: groups,
        whistleRepository: FakeWhistleRepository(),
        messageDeletion: FakeMessageDeletionRepository(),
        flush: FlushControlOutboxUseCase(repository: FakeControlOutboxRepository()),
        setups: StubChatSetups()),
      getMediatorServiceEndpointUseCase: GetMediatorServiceEndpointUseCase(
        mediatorEndpointRepository: mediatorEndpoint),
      linkConfirmation: linkConfirmation,
      prepareScanVerificationUseCase: PrepareScanVerificationUseCase(verification: verification),
      recogniseCodeUseCase: RecogniseCodeUseCase(
        verification: verification, inviteRepository: invites, log: NyxLog(.contacts)),
      confirmInPersonUseCase: ConfirmInPersonUseCase(
        verification: verification,
        flushControlOutbox: FlushControlOutboxUseCase(repository: FakeControlOutboxRepository())),
      showContactExists: { [recognised, verifyInPerson] id, name, verify in
        recognised.withLock { $0.append((id, name, verify != nil)) }
        verifyInPerson.withLock { $0 = verify }
      },
      mediatorDid: Self.mediatorDid,
      canSendFrom: canSendFrom,
      discardDid: { [discards] did in discards.withLock { $0.append(did) } },
      codeRelay: codeRelay,
      globalErrorHandler: errorHandler,
      currentTimeMillis: { [wallClock] in wallClock.currentTimeMillis },
      newConversationId: { "pending-1" }
    )
  }

  /// A view model whose tab has appeared and settled: Android's `createViewModel()`, whose `init`
  /// checks the camera and follows the connection.
  func appearedViewModel(
    logSink: (any LogSink)? = nil, canSendFrom: (@Sendable (String) async -> Bool)? = nil,
    codeRelay: (any CodeRelay)? = nil
  ) async -> QrScanViewModel {
    let viewModel = BaseViewModel.$testLogSink.withValue(logSink) {
      makeViewModel(canSendFrom: canSendFrom, codeRelay: codeRelay)
    }
    confirmationRun.follow(linkConfirmation)
    viewModel.onAppear()
    await settle(viewModel)
    return viewModel
  }

  /// Waits until the connection's observer is back for its next value, the pending invite's
  /// observer is reading the store, and every other job is done: the two observers never end, so
  /// `advanceUntilIdle()` would wait for nothing.
  func settle(_ viewModel: QrScanViewModel) async {
    #expect(
      await waitUntil {
        socket.connectionReadersPastFirstValue >= 1 && pendingInvites.readerCount >= 1
          && viewModel.runningJobCount == 1
      })
  }

  /// Lets the wait for a connection that never comes run out, once the flow has begun it.
  func giveUpWaiting() async {
    await connectionWait.giveUp()
  }

  /// A link for `code` waiting in the store, and the confirmation for `name` up: what the user
  /// sees once a link was opened.
  func offerLink(_ code: String = scannedQr, shows name: String, in viewModel: QrScanViewModel)
    async
  {
    pendingInvites.offer(code)
    #expect(await waitUntil { linkConfirmation.link == LinkConfirm(name: name) })
  }

  /// The camera ready, the scanned payload valid and a server DID on file: Android's
  /// `stubScanReady()`, which these stubs are by default.
  func stubScanReady() {
    checkCameraHardware.stub(.success(hasCameraHardware: true))
    getCameraPermissionState.stub(.success(permissionState: .granted))
    validateConnectionCode.stub(.success(isValid: true))
    stopQrScanning.stub(.success)
    getServerDid.stub("did:peer:2.EzServerDid")
  }

  /// Scans `scannedQr` through the AUTH, so the invite modal is asked for and
  /// `onInviteCompleted(_:)` can run: Android's `scanThroughAuth()`.
  func scanThroughAuth(intake: ScanIntake = .camera) async -> QrScanViewModel {
    stubScanReady()
    navia.stub { $0.generateDID = { _, _ in .success(Self.myPairwiseDid) } }
    invites.stub { $0.sendAuthMessage = { _, _ in .success("auth-id") } }
    let viewModel = await appearedViewModel()
    viewModel.onQrCodeScanned(Self.scannedQr, intake: intake)
    await settle(viewModel)
    return viewModel
  }

  /// The conversations the repository was asked to create, in order.
  var createdConversations: [Conversation] {
    messages.calls.compactMap {
      if case .createConversation(let conversation) = $0 { return conversation }
      return nil
    }
  }

  /// The conversations the repository was asked to delete, in order.
  var deletedConversationIds: [String] {
    messages.calls.compactMap {
      if case .deleteConversation(let id) = $0 { return id }
      return nil
    }
  }

  /// The INVITEs sent, in order.
  var sentInvites: [FakeInviteRepository.Call] {
    invites.calls.filter {
      if case .sendInviteMessage = $0 { return true }
      return false
    }
  }

  /// The AUTHs sent, in order.
  var sentAuths: [FakeInviteRepository.Call] {
    invites.calls.filter {
      if case .sendAuthMessage = $0 { return true }
      return false
    }
  }

  /// The DIDs Navia was asked to generate, in order.
  var generatedDids: [FakeNaviaRepository.Call] {
    navia.calls.filter {
      if case .generateDID = $0 { return true }
      return false
    }
  }
}

/// The Scan code tab: nyx-android's `QrScanViewModelTest`, with the same names.
///
/// Android ignores four cases, which expect a granted permission to start the repository's scan
/// and its stream to hand in the code; neither view model starts it, and the camera hands each
/// code to `onQrCodeScanned`. "invalid QR code scanned shows error" runs here, the code handed in
/// as the camera hands it; the other three are not ported, as each expects the scan started or
/// `isValidCode` set, which neither view model does (parity.md). Where Android's log line carries
/// an emoji and is checked for a throwable, the line here has neither. The cases after Android's
/// pin what the port adds.

/// What `AwaitInviteConnectionUseCase` reads beside the socket, all the test's to set.
struct InviteConnectionRig {
  let clock = TestClock()
  let network = FakeNetworkConnectivityRepository()
  let routes = FakeMediatorRouteRepository()
  let locked = StateCell(false)

  func useCase(over socket: FakeWebSocketRepository) -> AwaitInviteConnectionUseCase {
    AwaitInviteConnectionUseCase(
      observeConnection: ObserveWebSocketConnectionUseCase(webSocketRepository: socket),
      routes: routes, network: network, observeIsLocked: { [locked] in locked.observe() },
      clock: clock)
  }

  /// Whether a flow waits now.
  func isWaiting() async -> Bool {
    await waitUntil { clock.sleeperCount == 1 }
  }

  func giveUp() async {
    #expect(await isWaiting())
    clock.advance(by: AppConstants.WebSocket.sendWaitForAuth)
  }
}
