import CoreGraphics
import NyxDomain
import NyxL10n
import NyxTestSupport
import Testing

@testable import FeatureContacts

/// What a `QrGenerateViewModel` takes, as nyx-android's test sets it up: the mediator connection
/// up, which starts the generation, a stored user, and a code that generates.
@MainActor
struct QrGenerateFixture {
  static let image = FakeQrCodeRenderer.image

  static func user(displayName: String = "Test User") -> User {
    User(displayName: displayName, avatar: nil, biometricsEnabled: false)
  }

  static func qrData(did: String, nonce: String = "nonce", name: String = "Test User") -> String {
    #"{"did":"\#(did)","nonce":"\#(nonce)","name":"\#(name)"}"#
  }

  let socket = FakeWebSocketRepository(connected: true)
  let getUserProfile = StubNoParamsUseCase(
    GetUserProfileUseCase.Result.success(QrGenerateFixture.user()))
  let generateInviteQrCode = StubUseCase<String, GenerateInviteQrCodeWithRetryUseCase.Result>(
    .success(qrCode: QrGenerateFixture.image, qrData: QrGenerateFixture.qrData(did: "test_did")))
  let connectionWait = InviteConnectionRig()
  let renderer = FakeQrCodeRenderer()
  let qrErrors = RecordingQrErrorProvider()
  let errorHandler = RecordingErrorHandler()
  let invites = FakeInviteRepository()
  /// The names of the contacts a scan of this device's code verified, as the shell announces them.

  /// A view model over the fakes, not yet on screen.
  func makeViewModel(knownFree: @escaping @Sendable () async -> Bool = { false })
    -> QrGenerateViewModel
  {
    QrGenerateViewModel(
      generateInviteQrCodeWithRetryUseCase: generateInviteQrCode,
      getUserProfileUseCase: getUserProfile,
      observeWebSocketConnectionUseCase: ObserveWebSocketConnectionUseCase(
        webSocketRepository: socket),
      awaitInviteConnection: connectionWait.useCase(over: socket),
      qrErrorProvider: qrErrors,
      markInviteExportedUseCase: MarkInviteExportedUseCase(inviteRepository: invites),
      createInviteCodeUseCase: CreateInviteCodeUseCase(inviteRepository: invites),
      revokeInviteCodeUseCase: RevokeInviteCodeUseCase(inviteRepository: invites),
      knownFree: knownFree,
      globalErrorHandler: errorHandler
    )
  }

  /// A view model whose tab has appeared and settled: Android's construction, whose `init`
  /// follows the connection.
  func appearedViewModel() async -> QrGenerateViewModel {
    let viewModel = makeViewModel()
    viewModel.onAppear()
    await settle(viewModel)
    return viewModel
  }

  /// Waits until the connection's observer is back for its next value and every other job is
  /// done: the observer never ends, so `advanceUntilIdle()` would wait for nothing.
  func settle(_ viewModel: QrGenerateViewModel) async {
    #expect(
      await waitUntil {
        socket.connectionReadersPastFirstValue >= 1 && viewModel.runningJobCount == 1
      })
  }

  /// Waits until the view model has seen the connection go `connected` and every job but the
  /// observer is done. The observer starts any generation in the same turn it records the value.
  func settle(_ viewModel: QrGenerateViewModel, connected: Bool) async {
    #expect(
      await waitUntil {
        viewModel.state.isWebSocketConnected == connected && viewModel.runningJobCount == 1
      })
  }
}

/// The Generate code tab: nyx-android's `QrGenerateViewModelTest`, case for case, with the same
/// names. Android ignores five of them, as the generation its `init` starts does not run on its
/// test dispatcher; they run here, the view model starting on `onAppear()`. One of them expects
/// "did:peer:1234567890a...4567890", seven characters after the dots where the formatter keeps
/// eight; it expects the eight here (parity.md). The cases after Android's pin what the port adds.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct QrGenerateViewModelTests {
  let fixture = QrGenerateFixture()

  @Test("generateDidAndQrCode succeeds when both use cases succeed")
  func generationSucceeds() async {
    // Given both use cases succeed
    fixture.getUserProfile.stub(.success(QrGenerateFixture.user(displayName: "John Doe")))
    fixture.generateInviteQrCode.stub(
      .success(
        qrCode: QrGenerateFixture.image,
        qrData: #"{"did":"did:peer:test123","nonce":"nonce123","name":"John Doe"}"#))

    // When the view model is created, connected
    let viewModel = await fixture.appearedViewModel()

    // Then it has the DID and the QR code
    let state = viewModel.state
    #expect(state.generatedDid == "did:peer:test123")
    #expect(state.qrCodeImage === QrGenerateFixture.image)
    #expect(!state.isLoading)
    #expect(state.shouldShowQrCode)
    #expect(fixture.generateInviteQrCode.calls == ["John Doe"])
  }

  @Test("generateDidAndQrCode shows error when user profile not found")
  func errorWhenNoUser() async {
    fixture.getUserProfile.stub(.noUser)

    let viewModel = await fixture.appearedViewModel()

    let state = viewModel.state
    #expect(state.shouldShowError)
    #expect(!state.isLoading)
    #expect(fixture.qrErrors.messages == [.resource(.qrGenerateErrorNoProfile)])
  }

  @Test("generateDidAndQrCode shows error when QR generation fails")
  func errorWhenGenerationFails() async {
    fixture.generateInviteQrCode.stub(
      .error(errorType: "DatabaseError", attemptsUsed: 3))

    let viewModel = await fixture.appearedViewModel()

    let state = viewModel.state
    #expect(state.shouldShowError)
    #expect(!state.isLoading)
    // The attempts are quoted, the failure's type is not
    #expect(
      fixture.qrErrors.messages == [.resource(.inviteErrorQrGenerationFailed, formatArgs: [3])])
  }

  @Test("a linked device at Maximum is sent to the main device instead of shown a code")
  func mainOnlyCode() async {
    fixture.generateInviteQrCode.stub(.mainOnly)

    let viewModel = await fixture.appearedViewModel()

    #expect(!viewModel.state.isLoading)
    #expect(viewModel.state.wordCode.isEmpty && !viewModel.state.isGeneratingCode)
    #expect(fixture.qrErrors.messages == [.resource(.maximumFromMainDevice)])
  }

  @Test("generateDidAndQrCode says it needs a connection when the socket drops before the code")
  func needsConnectionWhenGenerationRefused() async {
    fixture.generateInviteQrCode.stub(.needsConnection)

    let viewModel = await fixture.appearedViewModel()

    #expect(!viewModel.state.isLoading)
    #expect(!viewModel.state.isGeneratingQrCode)
    #expect(fixture.qrErrors.messages == [.resource(.errorNeedsConnection)])
  }

  @Test("onRefreshCode generates new QR code")
  func refreshGeneratesNewCode() async {
    // Given an initial generation
    fixture.generateInviteQrCode.stub(
      .success(
        qrCode: QrGenerateFixture.image,
        qrData: QrGenerateFixture.qrData(did: "initial_did", nonce: "initial_nonce")))
    let viewModel = await fixture.appearedViewModel()
    #expect(viewModel.state.generatedDid == "initial_did")
    fixture.generateInviteQrCode.stub(
      .success(
        qrCode: QrGenerateFixture.image,
        qrData: QrGenerateFixture.qrData(did: "refreshed_did", nonce: "refreshed_nonce")))

    // When refreshed
    viewModel.onRefreshCode()
    await fixture.settle(viewModel)

    // Then it has the refreshed DID
    #expect(viewModel.state.generatedDid == "refreshed_did")
    #expect(fixture.generateInviteQrCode.calls == ["Test User", "Test User"])
  }

  @Test("formatDidForDisplay formats long DIDs correctly")
  func formatsLongDid() async {
    let longDid = "did:peer:1234567890abcdefghijklmnopqrstuvwxyz1234567890"
    fixture.generateInviteQrCode.stub(
      .success(qrCode: QrGenerateFixture.image, qrData: QrGenerateFixture.qrData(did: longDid)))

    let viewModel = await fixture.appearedViewModel()

    // Twenty code units, the dots, and the last eight.
    #expect(viewModel.state.displayDid == "did:peer:1234567890a...34567890")
  }

  @Test("formatDidForDisplay does not format short DIDs")
  func keepsShortDid() async {
    fixture.generateInviteQrCode.stub(
      .success(qrCode: QrGenerateFixture.image, qrData: QrGenerateFixture.qrData(did: "test")))

    let viewModel = await fixture.appearedViewModel()

    #expect(viewModel.state.displayDid == "test")
  }

  @Test("loading states are updated correctly during generation")
  func loadingStatesEndCleared() async {
    let viewModel = await fixture.appearedViewModel()

    let state = viewModel.state
    #expect(!state.isLoading)
    #expect(!state.isGeneratingDid)
    #expect(!state.isGeneratingQrCode)
  }

  // MARK: The port's own cases

  @Test("nothing runs until the tab appears")
  func nothingRunsBeforeAppearing() async {
    let viewModel = fixture.makeViewModel()
    await Task.yield()

    #expect(viewModel.runningJobCount == 0)
    #expect(fixture.generateInviteQrCode.calls.isEmpty)
  }

  @Test("a code that could not be made is made once the socket comes up, and only once")
  func generatesOnceOnFirstConnection() async {
    fixture.socket.connected = false
    let viewModel = fixture.makeViewModel()
    viewModel.onAppear()
    await fixture.connectionWait.giveUp()
    await fixture.settle(viewModel)
    #expect(fixture.generateInviteQrCode.calls.isEmpty)

    fixture.socket.connected = true
    await fixture.settle(viewModel, connected: true)
    #expect(fixture.generateInviteQrCode.calls.count == 1)
    #expect(viewModel.state.isWebSocketConnected)

    fixture.socket.connected = false
    await fixture.settle(viewModel, connected: false)
    fixture.socket.connected = true
    await fixture.settle(viewModel, connected: true)
    #expect(fixture.generateInviteQrCode.calls.count == 1)
  }

  @Test("a second appearance does not follow the connection twice")
  func appearsOnce() async {
    let viewModel = await fixture.appearedViewModel()

    viewModel.onAppear()

    #expect(viewModel.runningJobCount == 1)
  }

  @Test("the screen says it is connecting until the socket is up, then makes the code")
  func makesTheCodeOnceConnected() async {
    fixture.socket.connected = false
    let viewModel = fixture.makeViewModel()
    viewModel.onAppear()
    #expect(await fixture.connectionWait.isWaiting())
    #expect(viewModel.state.isConnecting)
    #expect(viewModel.state.shouldShowLoading)

    fixture.connectionWait.clock.advance(by: .seconds(3))
    fixture.socket.connected = true
    await fixture.settle(viewModel, connected: true)

    #expect(!viewModel.state.isConnecting)
    #expect(viewModel.state.shouldShowQrCode)
    #expect(fixture.generateInviteQrCode.calls.count == 1)
    #expect(fixture.qrErrors.messages.isEmpty)
  }

  @Test(
    "a socket that never comes up says which it is, and Refresh tries again",
    arguments: [
      (NetworkStatus.noConnection, L10nKey.errorNoInternet),
      (NetworkStatus.connected, L10nKey.errorNeedsConnection),
    ])
  func refreshWithoutConnection(status: NetworkStatus, message: L10nKey) async {
    fixture.socket.connected = false
    fixture.connectionWait.network.setStatus(status)
    let viewModel = fixture.makeViewModel()
    viewModel.onAppear()
    await fixture.connectionWait.giveUp()
    await fixture.settle(viewModel)

    #expect(fixture.qrErrors.messages == [.resource(message)])
    #expect(!viewModel.state.isLoading)
    #expect(fixture.generateInviteQrCode.calls.isEmpty)

    fixture.socket.connected = true
    viewModel.onRefreshCode()
    await fixture.settle(viewModel, connected: true)

    #expect(viewModel.state.shouldShowQrCode)
  }

  @Test("the loading flags are set before the job runs")
  func loadingIsSetBeforeTheJob() async {
    let viewModel = await fixture.appearedViewModel()

    viewModel.onRefreshCode()

    #expect(viewModel.state.isLoading)
    #expect(viewModel.state.isGeneratingDid)
    #expect(!viewModel.state.showSuccessMessage)
    #expect(viewModel.state.shouldShowLoading)
    await fixture.settle(viewModel)
    #expect(viewModel.state.showSuccessMessage)
  }

  @Test("an unexpected failure shows the generic error string, never the failure's text")
  func thrownErrorShowsUnexpectedError() async {
    fixture.getUserProfile.stub(throwing: KotlinException("Database is locked for did:peer:2.own"))

    let viewModel = await fixture.appearedViewModel()

    #expect(fixture.qrErrors.messages == [.resource(.errorUnknownError)])
    #expect(!viewModel.state.shouldShowLoading)
    #expect(viewModel.state.shouldShowError)
  }

  @Test("a cancelled generation shows no error")
  func cancelledGenerationShowsNoError() async {
    fixture.generateInviteQrCode.stub(throwing: CancellationError())

    let viewModel = await fixture.appearedViewModel()

    #expect(fixture.qrErrors.messages.isEmpty)
    #expect(fixture.errorHandler.errors.isEmpty)
    #expect(!viewModel.state.shouldShowLoading)
  }

  @Test("a cancelled generation clears the flags and shows no banner")
  func cancelledGenerationShowsNoBanner() async {
    fixture.getUserProfile.stub(throwing: CancellationError())

    let viewModel = await fixture.appearedViewModel()

    #expect(fixture.qrErrors.messages.isEmpty)
    #expect(fixture.errorHandler.errors.isEmpty)
    #expect(!viewModel.state.shouldShowLoading)
  }

  @Test("the DID is read from the QR data, or empty when the data has none")
  func extractsDid() {
    #expect(
      QrGenerateViewModel.extractDid(fromQrData: QrGenerateFixture.qrData(did: "did:peer:x"))
        == "did:peer:x")
    #expect(QrGenerateViewModel.extractDid(fromQrData: #"{"nonce":"n"}"#) == "")
    #expect(QrGenerateViewModel.extractDid(fromQrData: "not json") == "")
  }

  @Test("a DID of 35 code units shows whole, one of 36 shortened")
  func formatBoundary() {
    let thirtyFive = String(repeating: "a", count: 35)
    #expect(QrGenerateViewModel.formatDidForDisplay(thirtyFive) == thirtyFive)
    let thirtySix = String(repeating: "a", count: 28) + "bcdefghi"
    #expect(
      QrGenerateViewModel.formatDidForDisplay(thirtySix)
        == String(repeating: "a", count: 20) + "...bcdefghi")
  }

  @Test("the tab shows the spinner, the code or the error, from the state")
  func derivedVisibility() {
    var state = QrGenerateUiState()
    #expect(state.shouldShowError)
    #expect(!state.shouldShowLoading)
    #expect(!state.shouldShowQrCode)

    state.isGeneratingQrCode = true
    #expect(state.shouldShowLoading)
    #expect(!state.shouldShowError)

    state.isGeneratingQrCode = false
    state.generatedDid = "did:peer:x"
    #expect(!state.shouldShowQrCode)
    state.qrCodeImage = QrGenerateFixture.image
    #expect(state.shouldShowQrCode)
    state.isLoading = true
    #expect(!state.shouldShowQrCode)
  }

  @Test("the free note waits for the account's own state, and is off while it is unknown")
  func freeNote() async {
    let fixture = QrGenerateFixture()

    #expect(await fixture.makeViewModel().isKnownFree() == false)
    #expect(await fixture.makeViewModel(knownFree: { true }).isKnownFree())
  }
}
