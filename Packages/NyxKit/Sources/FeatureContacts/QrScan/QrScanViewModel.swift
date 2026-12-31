import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import Observation

/// The Scan code tab's logic.
///
/// It checks the camera and its permission, then takes each code the camera reads
/// (`onQrCodeScanned(_:)`) through the connection flow: validate the code, read the inviter's DID,
/// nonce and name from it, generate my pairwise DID for them, routed through the mediator, send
/// the AUTH, and ask for the invite modal (`showInviteModal`). The modal's Invite calls
/// `onInviteCompleted(_:)`, which writes the PENDING conversation and sends the INVITE.
///
/// A code is taken at most once every `scanCooldownMs`, and a code whose flow is still running is
/// not taken again until that flow ends: the invite modal asked for, an error, or a cancel. Android
/// guards the code only while it is parsed, so the same code still in view after the cooldown
/// starts a second flow during a slow AUTH (parity.md). The camera itself is the tab's
/// (`QrCameraController`), which hands each code in; `pauseScanning()` and `resumeScanning()`
/// follow the app's modals, as on Android.
///
/// Logs say which step ran or failed, with no DID, nonce, name or message text: a failure is named
/// by its type, where Android also writes the server and pairwise DIDs in debug lines.
///
/// An invite link opened from outside waits in the `PendingInviteStore`, and the app asks "Add
/// <name>?" over whatever screen is up (`InviteLinkConfirmation`, shown by the shell). Nothing goes
/// to the mediator until `onLinkConfirmed(_:)`, which runs the same flow as a scan of the code. A
/// QR code that holds an invite link goes through the same flow: it waits in the store as a link opened from outside does, and is not offered
/// again while the camera still reads it after Add or Cancel. The payload and the name are never
/// logged.
///
/// Before anything is sent, a scan of a code reads the set of tags the code's owner published
/// beside it and looks for a chat of this device in it (`RecogniseCodeUseCase`). Nothing goes to
/// the owner, so a match leaves no trace there: the flow ends with no AUTH and no invite, the scan
/// DID is given up and the app's modals offer the chat, and after a camera scan also the
/// person's "verified in person". A set that cannot be read or holds no chat of ours lets the
/// invite modal follow as it would have. A camera code that has been through a flow is not taken
/// again while the camera still reads it.
///
/// Nothing runs as the view model is made: the tab calls `onAppear()`, which checks the camera and
/// follows the mediator connection, where Android starts in `init`. The shell's own copy, which
/// runs the flow of a confirmed link with no camera, calls `followConnection()` alone.
@MainActor
@Observable
public final class QrScanViewModel: BaseViewModel {
  public private(set) var state = QrScanUiState()

  private let checkCameraHardwareUseCase: any UseCase<Void, CheckCameraHardwareUseCase.Result>
  private let getCameraPermissionStateUseCase:
    any UseCase<Void, GetCameraPermissionStateUseCase.Result>
  private let requestCameraPermissionUseCase:
    any UseCase<Void, RequestCameraPermissionUseCase.Result>
  private let startQrScanningUseCase: any UseCase<Void, StartQrScanningUseCase.Result>
  private let stopQrScanningUseCase: any UseCase<Void, StopQrScanningUseCase.Result>
  private let validateConnectionCodeUseCase:
    any UseCase<String, ValidateConnectionCodeUseCase.Result>
  private let sendAuthMessageUseCase: SendAuthMessageUseCase
  /// Whether a frame from the DID can leave: its own link for a mailbox, the main socket for any
  /// other. Nil follows the main socket.
  private let canSendFrom: (@Sendable (String) async -> Bool)?
  private let codeRelay: (any CodeRelay)?
  /// Gives up the receive DID a scan made when the scan ends with no chat: a mailbox it minted is
  /// closed, any other DID needs nothing. Nil gives none up.
  private let discardDid: (@Sendable (String) async -> Void)?
  private let sendInviteMessageUseCase: SendInviteMessageUseCase
  private let takeInviteCodeUseCase: TakeInviteCodeUseCase
  private let wordCode: WordCode
  /// The attempts refused for payment, which outlive this view model.
  private let unpaidCodes: UnpaidCodeStore
  private let generatePairwiseDidUseCase: GeneratePairwiseDidUseCase
  private let getUserProfileUseCase: any NoParamsUseCase<GetUserProfileUseCase.Result>
  private let observeWebSocketConnectionUseCase: any NoParamsSyncUseCase<AsyncStream<Bool>>
  private let getServerDidUseCase: any NoParamsUseCase<String?>
  private let createConversationUseCase: CreateConversationUseCase
  private let deleteConversationUseCase: DeleteConversationUseCase
  private let getMediatorServiceEndpointUseCase: GetMediatorServiceEndpointUseCase
  private let linkConfirmation: InviteLinkConfirmation
  private let prepareScanVerificationUseCase: PrepareScanVerificationUseCase
  private let recogniseCodeUseCase: RecogniseCodeUseCase
  private let confirmInPersonUseCase: ConfirmInPersonUseCase
  private let showContactExists: @MainActor (String, String, (@MainActor () async -> Void)?) -> Void
  /// A first contact this account has no token for: opens the paywall.
  /// Opens the paywall, unless the account has a subscription whose tokens are not in yet;
  /// answers whether it opened.
  private let onNeedsSubscription: @MainActor () async -> Bool
  private let mediatorDid: String
  private let currentTimeMillis: @MainActor () -> Int64
  private let awaitInviteConnection: AwaitInviteConnectionUseCase
  private let newConversationId: @MainActor () -> String

  /// The errors that say what this device lacks, not how the last scan went.
  private static let deviceErrors: Set<QrScanError> = [
    .noCamera, .cameraCheckFailed, .permissionCheckFailed,
  ]

  @ObservationIgnored private var hasAppeared = false
  @ObservationIgnored private var isFollowingConnection = false
  @ObservationIgnored private var codeAttempt: CodeAttempt?
  @ObservationIgnored private var attemptExpiry: Task<Void, Never>?
  @ObservationIgnored private var lockedWhileSending = false
  /// The last scan's flow and how its code arrived, and the last typed code's request: a flow that
  /// waits for the connection is ended by cancelling its job.
  @ObservationIgnored private var flowJob: Task<Void, Never>?
  @ObservationIgnored private var flowIntake: ScanIntake?
  @ObservationIgnored private var codeJob: Task<Void, Never>?
  /// The code of each flow still running, by the flow's number: a code here is not taken again.
  /// A flow cancelled before its job starts keeps its entry, which happens only once the view
  /// model is cleared, when no code is taken any more.
  @ObservationIgnored private var codesInFlight: [Int: String] = [:]
  @ObservationIgnored private var nextFlowNumber = 0
  /// The camera code whose flow last reached the invite modal or ended at a contact it already
  /// has, and when the camera last read it. The camera comes back when the modal closes, with the
  /// code often still in view, so the code is let through only once the camera has not read it for
  /// `scanCooldownMs`; the clock restarts when the camera does.
  @ObservationIgnored private var answeredCode: (code: String, lastReadAtMs: Int64)?

  /// - Parameters:
  ///   - mediatorDid: the mediator's fixed DID, the one routing key of my pairwise DID: Android's
  ///     `BuildConfig.FIXED_MEDIATOR_DID`, which the composition root takes from the mediator
  ///     endpoint.
  ///   - currentTimeMillis: the wall clock in milliseconds since 1970, for the scan cooldown and
  ///     the PENDING conversation's times.
  ///   - newConversationId: the id of a new PENDING conversation.
  public init(
    checkCameraHardwareUseCase: any UseCase<Void, CheckCameraHardwareUseCase.Result>,
    getCameraPermissionStateUseCase: any UseCase<Void, GetCameraPermissionStateUseCase.Result>,
    requestCameraPermissionUseCase: any UseCase<Void, RequestCameraPermissionUseCase.Result>,
    startQrScanningUseCase: any UseCase<Void, StartQrScanningUseCase.Result>,
    stopQrScanningUseCase: any UseCase<Void, StopQrScanningUseCase.Result>,
    validateConnectionCodeUseCase: any UseCase<String, ValidateConnectionCodeUseCase.Result>,
    sendAuthMessageUseCase: SendAuthMessageUseCase,
    sendInviteMessageUseCase: SendInviteMessageUseCase,
    takeInviteCodeUseCase: TakeInviteCodeUseCase,
    wordCode: WordCode,
    unpaidCodes: UnpaidCodeStore,
    generatePairwiseDidUseCase: GeneratePairwiseDidUseCase,
    getUserProfileUseCase: any NoParamsUseCase<GetUserProfileUseCase.Result>,
    observeWebSocketConnectionUseCase: any NoParamsSyncUseCase<AsyncStream<Bool>>,
    awaitInviteConnection: AwaitInviteConnectionUseCase,
    getServerDidUseCase: any NoParamsUseCase<String?>,
    createConversationUseCase: CreateConversationUseCase,
    deleteConversationUseCase: DeleteConversationUseCase,
    getMediatorServiceEndpointUseCase: GetMediatorServiceEndpointUseCase,
    linkConfirmation: InviteLinkConfirmation,
    prepareScanVerificationUseCase: PrepareScanVerificationUseCase,
    recogniseCodeUseCase: RecogniseCodeUseCase,
    confirmInPersonUseCase: ConfirmInPersonUseCase,
    showContactExists:
      @escaping @MainActor (String, String, (@MainActor () async -> Void)?) -> Void,
    onNeedsSubscription: @escaping @MainActor () async -> Bool = { false },
    mediatorDid: String,
    canSendFrom: (@Sendable (String) async -> Bool)? = nil,
    discardDid: (@Sendable (String) async -> Void)? = nil,
    codeRelay: (any CodeRelay)? = nil,
    globalErrorHandler: (any ErrorHandler)? = nil,
    currentTimeMillis: @escaping @MainActor () -> Int64 = {
      Int64((Date().timeIntervalSince1970 * 1_000).rounded(.down))
    },
    newConversationId: @escaping @MainActor () -> String = { UUID().uuidString.lowercased() }
  ) {
    self.checkCameraHardwareUseCase = checkCameraHardwareUseCase
    self.getCameraPermissionStateUseCase = getCameraPermissionStateUseCase
    self.requestCameraPermissionUseCase = requestCameraPermissionUseCase
    self.startQrScanningUseCase = startQrScanningUseCase
    self.stopQrScanningUseCase = stopQrScanningUseCase
    self.validateConnectionCodeUseCase = validateConnectionCodeUseCase
    self.sendAuthMessageUseCase = sendAuthMessageUseCase
    self.sendInviteMessageUseCase = sendInviteMessageUseCase
    self.takeInviteCodeUseCase = takeInviteCodeUseCase
    self.wordCode = wordCode
    self.unpaidCodes = unpaidCodes
    self.generatePairwiseDidUseCase = generatePairwiseDidUseCase
    self.getUserProfileUseCase = getUserProfileUseCase
    self.observeWebSocketConnectionUseCase = observeWebSocketConnectionUseCase
    self.awaitInviteConnection = awaitInviteConnection
    self.getServerDidUseCase = getServerDidUseCase
    self.canSendFrom = canSendFrom
    self.codeRelay = codeRelay
    self.discardDid = discardDid
    self.createConversationUseCase = createConversationUseCase
    self.deleteConversationUseCase = deleteConversationUseCase
    self.getMediatorServiceEndpointUseCase = getMediatorServiceEndpointUseCase
    self.linkConfirmation = linkConfirmation
    self.prepareScanVerificationUseCase = prepareScanVerificationUseCase
    self.recogniseCodeUseCase = recogniseCodeUseCase
    self.confirmInPersonUseCase = confirmInPersonUseCase
    self.showContactExists = showContactExists
    self.onNeedsSubscription = onNeedsSubscription
    self.mediatorDid = mediatorDid
    self.currentTimeMillis = currentTimeMillis
    self.newConversationId = newConversationId
    super.init(logCategory: .contacts, globalErrorHandler: globalErrorHandler)
  }

  /// Checks the camera and follows the mediator connection, the first time the tab appears.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    checkCameraHardware()
    followConnection()
  }

  /// Follows the mediator connection alone, for the copy that runs a confirmed link's flow with
  /// no camera: the flow reads whether the socket is up.
  public func followConnection() {
    guard !isFollowingConnection else { return }
    isFollowingConnection = true
    observeWebSocketConnection()
  }

  /// The user tapped Add on the confirmation that showed `shownName`: the same flow as a scan of
  /// the code.
  public func onLinkConfirmed(_ shownName: String) {
    // While another flow waits for the connection the tap does nothing, and the link stays
    guard !state.isConnecting, !state.codeEntry.isConnecting else { return }
    switch linkConfirmation.confirm(shownName) {
    case .ignored: break
    case .lapsed: state.error = .linkInvalid
    case .claimed(let code): onQrCodeScanned(code, intake: .link)
    }
  }

  private func observeWebSocketConnection() {
    launchWithErrorHandling { [self] in
      for await isConnected in try observeWebSocketConnectionUseCase() {
        state.isWebSocketConnected = isConnected
      }
    }
  }

  /// Whether the device has a camera, then, when it has, its permission.
  private func checkCameraHardware() {
    // Set before the job starts, as Android's first line runs at once on Main.immediate.
    state.isLoading = true
    launchWithErrorHandling { [self] in
      switch try await checkCameraHardwareUseCase(()) {
      case .success(let hasCameraHardware):
        if hasCameraHardware {
          checkCameraPermission()
        } else {
          state.isLoading = false
          state.hasCameraHardware = false
          state.error = .noCamera
        }
      case .error:
        // A failed check counts as no camera, to be safe.
        state.isLoading = false
        state.hasCameraHardware = false
        state.error = .cameraCheckFailed
      }
    }
  }

  /// Reads the camera permission: granted, the tab is ready to scan. The camera preview calls it
  /// again once the system has answered its request.
  public func checkCameraPermission() {
    state.isLoading = true
    launchWithErrorHandling { [self] in
      switch try await getCameraPermissionStateUseCase(()) {
      case .success(let permissionState):
        state.isLoading = false
        state.cameraPermissionState = permissionState

        if permissionState == .granted {
          state.isScanning = true
        }
      case .error:
        state.isLoading = false
        state.error = .permissionCheckFailed
      }
    }
  }

  /// "Allow Camera": the camera preview shows, and it asks the system for the camera.
  public func onCameraPermissionRequested() {
    state.hasRequestedPermission = true
  }

  /// Marks scanning started and follows the repository's scan results; the codes themselves come
  /// from the camera, through `onQrCodeScanned(_:)`.
  private func startScanning() {
    launchWithErrorHandling { [self] in
      switch try await startQrScanningUseCase(()) {
      case .success(let scanResults):
        state.isScanning = true
        answeredCode?.lastReadAtMs = currentTimeMillis()

        launchWithErrorHandling { [self] in
          for await scanResult in scanResults {
            switch scanResult {
            case .success(let result):
              onQrCodeScanned(result.code, intake: .camera)
            case .error:
              state.error = .scanFailed
            case .loading:
              // Scanning goes on.
              break
            }
          }
        }
      case .error:
        state.error = .startFailed
      }
    }
  }

  /// Takes a code the camera read through the connection flow, unless one was taken less than
  /// `scanCooldownMs` ago or it is the code of a flow still running. The code is invitation
  /// material: it is never logged.
  ///
  /// `intake` is how the code reached this device. It travels with the scan to its PENDING row,
  /// where it decides whether the contact can be verified, so there is no default.
  public func onQrCodeScanned(_ code: String, intake: ScanIntake) {
    // While "Add <name>?" is up, or a flow waits for the connection, the camera must not start a
    // flow behind it
    guard !linkConfirmation.isAsking, intake == .link || !state.isConnecting else { return }

    let currentTime = currentTimeMillis()
    let currentState = state
    let invite = InviteLinkCodec.decode(code)

    // A link the user has just answered is not offered again while the camera still reads it,
    // which includes the cooldown of the flow that Add started.
    if let invite, linkConfirmation.wasJustAnswered(invite, cooldownMs: currentState.scanCooldownMs)
    {
      return
    }

    // The camera code that last went through a flow is not taken again while it stays in view.
    if intake == .camera, let answered = answeredCode, KotlinText.equals(answered.code, code),
      currentTime &- answered.lastReadAtMs < currentState.scanCooldownMs
    {
      answeredCode?.lastReadAtMs = currentTime
      return
    }

    // Kotlin's Long subtraction, which wraps.
    if currentTime &- currentState.lastScannedTime < currentState.scanCooldownMs {
      return
    }

    // An invite link in a QR code goes where a link opened from outside goes: confirmed with "Add
    // <name>?" before anything is sent. The code is a link, not a connection code, so no flow
    // starts from it here, and it leaves no cooldown behind for the tap on Add.
    if let invite {
      linkConfirmation.offerScanned(invite)
      return
    }

    if KotlinText.equals(code, currentState.scannedCode) && currentState.isProcessingCode {
      return
    }

    // Android's guard above ends once the code is parsed; this one holds until the flow ends, so
    // the same code still in view cannot start a second flow during a slow AUTH.
    if codesInFlight.values.contains(where: { KotlinText.equals($0, code) }) {
      return
    }

    // Set before the job starts, as Android's first line runs at once on Main.immediate, so a
    // second code read in the same turn meets the cooldown.
    state.scannedCode = code
    state.isProcessingCode = true
    state.lastScannedTime = currentTime
    // The last attempt's failure is old news once another starts; what the device lacks (a
    // camera, its permission) is not about an attempt and stays.
    state.error = state.error.flatMap { Self.deviceErrors.contains($0) ? $0 : nil }

    let flowNumber = nextFlowNumber
    nextFlowNumber &+= 1
    codesInFlight[flowNumber] = code

    flowIntake = intake
    flowJob = launchWithErrorHandling { [self] in
      // The flow ends with this job, whichever way it leaves.
      defer {
        codesInFlight[flowNumber] = nil
        if Task.isCancelled { state.isProcessingCode = false }
      }

      // A linked device holds no root key: the main device takes the code and sends the INVITE
      if let codeRelay, await codeRelay.isLinked() {
        stopScanning()
        try await scanThroughMainDevice(code, relay: codeRelay)
        if state.error != nil { resumeScanning() }
        return
      }

      var cameraStopped = false
      switch try await validateConnectionCodeUseCase(code) {
      case .success(let isValid):
        if isValid {
          stopScanning()
          cameraStopped = true
          try await parseQrCodeAndStartFlow(code, intake: intake)
        } else {
          state.isProcessingCode = false
          state.error = .invalidFormat
        }
      case .error:
        state.isProcessingCode = false
        state.error = .validationFailed
      }
      // A flow that stopped the camera and ended in an error, not at the invite modal, has nothing
      // else to bring it back: the person would read the error over a dead preview. The modal's
      // own close resumes it otherwise.
      if cameraStopped, state.error != nil, !state.showInviteModal { resumeScanning() }
    }
  }

  private func scanThroughMainDevice(_ code: String, relay: any CodeRelay) async throws {
    if let problem = try await waitForFlowConnection().scanError {
      keepLink()
      state.isProcessingCode = false
      state.error = problem
      return
    }
    let answer = await relay.scan(text: code)
    state.isProcessingCode = false
    switch answer {
    case .taken:
      markCodeAnswered(.camera)
      state.connectionFlowComplete = true
    case .mainAway:
      keepLink()
      state.error = .mainDeviceAway
    case .known: state.error = .alreadyContact
    case .invalid: state.error = .invalidFormat
    case .mainOnly: state.error = .mainOnly
    case .refused, .outdated, .clocksDiffer: state.error = .invitationSendFailed
    }
  }

  /// Reads the inviter's DID, nonce, name and `rk` from the code, then runs the flow. Only the parse is
  /// guarded: a failure further on is not a bad payload, and a cancellation is not a failure of
  /// either.
  private func parseQrCodeAndStartFlow(_ qrCode: String, intake: ScanIntake) async throws {
    let scannedData: ScannedQrData
    do {
      let qrJson = try InviteQrPayload(parsing: qrCode)
      scannedData = ScannedQrData(
        did: try qrJson.getString("did"),
        nonce: try qrJson.getString("nonce"),
        name: try qrJson.getString("name"),
        keys: try qrJson.getKeys(),
        intake: intake
      )
    } catch {
      state.isProcessingCode = false
      // No text: the parser's message can quote the scanned payload
      state.error = .parseFailed
      return
    }

    state.scannedQrData = scannedData
    state.isProcessingCode = false

    try await generateDidForContact(scannedData)
  }

  /// Generates my pairwise DID for the scanned contact, routed through the mediator's fixed DID
  /// only, once the server DID the socket authenticated with is on file; then the AUTH.
  private func generateDidForContact(_ scannedData: ScannedQrData) async throws {
    switch try await mintReceiveDid() {
    case .failed(let error):
      keepLink()
      state.error = error
    case .ready(let myPairwiseDid):
      state.myDidForContact = myPairwiseDid
      try await sendAuthMessage(myDid: myPairwiseDid, scannedData: scannedData)
    }
  }

  private enum MintedDid {
    case ready(String)
    case failed(QrScanError)
  }

  /// A new receive DID for a contact: a scanned code's and an entered word code's flows both start
  /// from it.
  private func mintReceiveDid() async throws -> MintedDid {
    let serverDid: String?
    do {
      serverDid = try await getServerDidUseCase()
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The type only: the message can name a Keystore alias.
      log.error("[SENDER] Server DID could not be read: \(errorTypeName(error))")
      serverDid = nil
    }
    guard serverDid != nil else { return .failed(.serverDidUnavailable) }

    log.debug("[SENDER] Server DID found")

    // The service endpoint is the mediator's own origin (https://host), from the build's mediator
    // URL.
    guard let serviceEndpoint = getMediatorServiceEndpointUseCase() else {
      log.error("[SENDER] Mediator origin is not configured")
      return .failed(.didGenerationFailed)
    }

    switch try await generatePairwiseDidUseCase(
      serviceEndpoint: serviceEndpoint, routingKeys: [mediatorDid]
    ).rethrowingCancellation() {
    case .success(let myPairwiseDid):
      log.debug("[SENDER] Pairwise DID generated")
      return .ready(myPairwiseDid)
    case .error:
      // No text: Navia's message can quote DIDs
      return .failed(.didGenerationFailed)
    case .loading:
      return .failed(.unexpectedState)
    }
  }

  // MARK: - A one-time word code

  /// How long an attempt is kept for a retry before its DID is withdrawn.
  static let codeAttemptLifetime: Duration = .seconds(600)

  /// Sends a request for the one-time word code in `text` (`docs/protocols/word-codes.md`):
  /// nothing leaves this device before the person taps send, and the whole exchange runs here. The
  /// text is read locally (a bad word or a bad check ends it with no network), a new receive DID is
  /// made, the slot is taken from that DID's own link, and the INVITE goes out with the profile's
  /// display name and `note`. There is no probe, no `known` tag and no `seen`, and no name of the owner is known:
  /// the PENDING row has none until the accept.
  public func onCodeSubmitted(_ text: String, note: String) {
    guard !state.codeEntry.isSending else { return }
    var code: Data
    switch wordCode.parse(text) {
    case .valid(let read): code = read
    case .unknownWord(let position): return codeProblem(.unknownWord(position: position))
    case .checksum: return codeProblem(.checksum)
    case .length: return codeProblem(.length)
    }
    state.codeEntry = CodeEntryState(isSending: true)
    let note = Self.cut(note, scalars: AppConstants.Invite.maxCodeNote)
    codeJob = launchWithErrorHandling { [self] in
      // A lock during the send ends the attempt however the send ended, a throw included, so a
      // stale flag cannot end a later attempt
      defer {
        code.wipeBytes()
        state.codeEntry.isSending = false
        if lockedWhileSending {
          lockedWhileSending = false
          endAttempt(withdrawing: true)
        }
      }
      if let codeRelay, await codeRelay.isLinked() {
        if try await canLeaveWithCode() {
          await requestThroughMainDevice(code, relay: codeRelay)
        }
      } else {
        try await requestWithCode(code, note: note)
      }
    }
  }

  /// A linked device holds no root key, so the main device takes the code and sends the INVITE
  /// (navia's `docs/protocol.md`, 7.7, `ask` with `take-code`). The note stays on this device.
  private func requestThroughMainDevice(_ code: Data, relay: any CodeRelay) async {
    let words = wordCode.words(of: code).joined(separator: " ")
    switch await relay.take(words: words) {
    case .taken: state.codeEntry = CodeEntryState(sent: true)
    case .mainAway: codeProblem(.mainDeviceAway)
    case .invalid: codeProblem(.invalid)
    case .mainOnly: codeProblem(.mainOnly)
    case .refused, .known, .outdated, .clocksDiffer: codeProblem(.failed)
    }
  }

  private func requestWithCode(_ code: Data, note: String) async throws {
    // A profile that cannot be read is no profile: the flow stops before a DID is made or a slot
    // taken
    guard case .success(let user) = try await readUserProfile() else {
      return codeProblem(.failed)
    }

    let attempt: CodeAttempt
    if let kept = codeAttempt, kept.code == code {
      guard try await canLeaveWithCode(from: kept.did) else { return }
      attempt = kept
    } else {
      endAttempt(withdrawing: true)
      if let unpaid = unpaidCodes.attempt(for: code) {
        guard try await canLeaveWithCode(from: unpaid.did) else { return }
        // The connection its DID was advertised on may have ended since
        guard case .success = try await sendAuthMessageUseCase.advertise(myDid: unpaid.did) else {
          return codeProblem(.failed)
        }
        attempt = unpaid
      } else {
        guard let made = try await newAttempt(at: code) else { return }
        attempt = made
      }
    }

    // From the take to the INVITE the flow is not cancelled: a take that lost its blob to a
    // cancellation would burn the code, and the claim is only kept for the retry
    let result = try await Task {
      try await self.takeAndSend(
        attempt, myName: user.displayName, note: note)
    }.value
    if let problem = result.problem {
      codeProblem(problem)
    } else {
      state.codeEntry = CodeEntryState(sent: true)
    }
    if result.finished { endAttempt(withdrawing: false) }
  }

  /// Waits for the connection before a typed code's request leaves; false once the sheet says why
  /// it cannot.
  private func canLeaveWithCode(from did: String? = nil) async throws -> Bool {
    let outcome = try await waitForConnection(from: did) { [self] waiting in
      state.codeEntry.isConnecting = waiting
    }
    guard let problem = outcome.codeProblem else { return true }
    codeProblem(problem)
    return false
  }

  /// A new receive DID, advertised, and a new claim for `code`; nil once the sheet says why the DID
  /// was not made or not advertised.
  private func newAttempt(at code: Data) async throws -> CodeAttempt? {
    guard case .ready(let myDid) = try await mintReceiveDid() else {
      codeProblem(.failed)
      return nil
    }
    // The mediator routes the accept to our DID only once it is advertised
    do {
      guard try await canLeaveWithCode(from: myDid) else {
        endAttempt(withdrawing: true, did: myDid)
        return nil
      }
      guard case .success = try await sendAuthMessageUseCase.advertise(myDid: myDid) else {
        endAttempt(withdrawing: true, did: myDid)
        codeProblem(.failed)
        return nil
      }
    } catch {
      endAttempt(withdrawing: true, did: myDid)
      throw error
    }
    let attempt = CodeAttempt(code: code, claim: TakeInviteCodeUseCase.newClaim(), did: myDid)
    keep(attempt)
    return attempt
  }

  private func takeAndSend(
    _ attempt: CodeAttempt, myName: String, note: String
  ) async throws -> (problem: CodeEntryProblem?, finished: Bool) {
    let taken: CodeTake
    if let invite = attempt.invite {
      taken = invite
    } else {
      taken = await takeInviteCodeUseCase(
        code: attempt.code, via: attempt.did, claim: attempt.claim)
    }
    guard case .taken(let ownerDid, let nonce, let keys, let kem) = taken else {
      switch taken {
      case .rateLimited(let retryAfter):
        return (.rateLimited(retryAfterSeconds: retryAfter), true)
      case .unavailable: return (.failed, false)
      default: return (.invalid, true)
      }
    }

    let pendingRow = pendingConversation(
      peerDid: ownerDid, myDid: attempt.did, myName: myName, contactName: "")
    if case .failure = try await createConversationUseCase(pendingRow) {
      log.error("[SENDER] Failed to create PENDING conversation")
      return (.failed, false)
    }
    let result = try await sendInviteMessageUseCase(
      myDid: attempt.did, contactDid: ownerDid, nonce: nonce, contactName: myName, keys: keys,
      kem: kem, note: note.isEmpty ? nil : note)
    switch result {
    case .success:
      log.info("[SENDER] Code request sent")
      unpaidCodes.forget(attempt.code)
      return (nil, true)
    case .failure(let failure) where failure is SendUnconfirmedError:
      // Written, and maybe not answered: the PENDING row stays, as for a scanned code
      unpaidCodes.forget(attempt.code)
      return (nil, true)
    case .failure(let failure) where failure is PaymentRequiredError:
      // The code is used up, so its invite waits for the subscription past the sheet and a lock
      var unpaid = attempt
      unpaid.invite = taken
      unpaidCodes.keep(unpaid)
      _ = try await deleteConversationUseCase(pendingRow.id)
      _ = await onNeedsSubscription()
      return (.failed, true)
    case .failure:
      // Nothing will answer an INVITE that never left: its row goes, and the attempt stays for the
      // retry, which takes the same blob again
      _ = try await deleteConversationUseCase(pendingRow.id)
      return (.failed, false)
    }
  }

  private func keep(_ attempt: CodeAttempt) {
    codeAttempt = attempt
    armExpiry()
  }

  private func armExpiry() {
    attemptExpiry?.cancel()
    attemptExpiry = Task { [weak self] in
      try? await Task.sleep(for: Self.codeAttemptLifetime)
      guard !Task.isCancelled else { return }
      await self?.expireAttempt()
    }
  }

  /// An attempt is never ended under a send in flight; the lifetime then starts again.
  private func expireAttempt() {
    guard !state.codeEntry.isSending else { return armExpiry() }
    endAttempt(withdrawing: true)
  }

  /// Wipes the attempt and, when it sent nothing, closes its receive DID. `did` closes one that
  /// never became an attempt.
  private func endAttempt(withdrawing: Bool, did: String? = nil) {
    attemptExpiry?.cancel()
    attemptExpiry = nil
    var toWithdraw = did
    if let attempt = codeAttempt {
      codeAttempt?.code.wipeBytes()
      codeAttempt?.claim.wipeBytes()
      codeAttempt = nil
      toWithdraw = attempt.did
    }
    guard withdrawing, let toWithdraw else { return }
    let useCase = takeInviteCodeUseCase
    Task { await useCase.withdraw(toWithdraw) }
  }

  /// `text` trimmed and cut to `scalars` Unicode scalars, and to `utf16` UTF-16 units when given
  /// (the wire's own count of a name), never read past `AppConstants.Invite.maxCodeInput` however
  /// long it is. A cut by scalar splits no scalar, and a pair of UTF-16 units is never cut apart.
  static func cut(_ text: String, scalars: Int, utf16: Int? = nil) -> String {
    let bounded = String.UnicodeScalarView(
      text.unicodeScalars.prefix(AppConstants.Invite.maxCodeInput))
    let trimmed = String(bounded).trimmingCharacters(in: .whitespacesAndNewlines)
    var out = String.UnicodeScalarView()
    var units = 0
    for scalar in trimmed.unicodeScalars.prefix(scalars) {
      units += scalar.utf16.count
      if let utf16, units > utf16 { break }
      out.append(scalar)
    }
    return String(out)
  }

  /// What is wrong with `text` as a code, read locally as the person types: a word that is not
  /// one, or a check that fails. Nothing for an unfinished code.
  public func previewCode(_ text: String) -> CodeEntryProblem? {
    switch wordCode.parse(text) {
    case .valid(var code):
      code.wipeBytes()
      return nil
    case .length: return nil
    case .unknownWord(let position): return .unknownWord(position: position)
    case .checksum: return .checksum
    }
  }

  private func codeProblem(_ problem: CodeEntryProblem) {
    state.codeEntry = CodeEntryState(problem: problem)
  }

  /// The app locked: a code kept for a retry (its claim, receive DID and text) is wiped and its DID
  /// withdrawn, unless it waits in `unpaidCodes`, and the sheet is cleared. A request in flight finishes first, then does the same.
  public func onAppLocked() {
    if state.codeEntry.isSending {
      lockedWhileSending = true
      return
    }
    state.codeEntry = CodeEntryState()
    endAttempt(withdrawing: true)
  }

  /// The sheet was closed or its sent notice was shown: an attempt that sent nothing is given up.
  /// While the request still waits for the connection, closing ends it.
  public func onCodeEntryDismissed() {
    guard !state.codeEntry.isSending || state.codeEntry.isConnecting else { return }
    if state.codeEntry.isConnecting { codeJob?.cancel() }
    state.codeEntry = CodeEntryState()
    endAttempt(withdrawing: true)
  }

  /// The Scan tab went away: a camera or image scan and a typed code that still wait for the
  /// connection end, with nothing sent. A link's flow is not this tab's.
  public func onScanScreenClosed() {
    if state.isConnecting, flowIntake != .link { flowJob?.cancel() }
    if state.codeEntry.isConnecting { codeJob?.cancel() }
  }

  /// `waitForConnection(from:)` of a scan's or a link's flow. A wait the lock ends puts the link
  /// back, so that Nyx asks about it again after the PIN.
  private func waitForFlowConnection(from did: String? = nil) async throws
    -> AwaitInviteConnectionUseCase.Outcome
  {
    do {
      return try await waitForConnection(from: did)
    } catch let cancellation as CancellationError {
      // The lock ends the wait and leaves the job running; a cancelled job is a teardown
      if !Task.isCancelled {
        state.isProcessingCode = false
        keepLink()
      }
      throw cancellation
    }
  }

  /// Waits for the connection before anything leaves from `did`. Throws when the wait ends because
  /// the screen closed or the app locked.
  private func waitForConnection(
    from did: String? = nil, onWaiting: (@MainActor (Bool) -> Void)? = nil
  ) async throws -> AwaitInviteConnectionUseCase.Outcome {
    // A mailbox DID sends from a link of its own, whatever the main socket does
    if let did, let canSendFrom, await canSendFrom(did) { return .connected }
    return try await awaitInviteConnection { waiting in
      if let onWaiting { onWaiting(waiting) } else { state.isConnecting = waiting }
    }
  }

  /// A link was taken from its store when the person tapped Add, so a flow that could not send
  /// puts it back.
  private func keepLink() {
    guard flowIntake == .link, !state.scannedCode.isEmpty else { return }
    // The cooldown of the attempt that failed must not swallow the next tap on Add
    state.lastScannedTime = 0
    linkConfirmation.keep(state.scannedCode)
  }

  /// Recognises the code, then sends the AUTH with my pairwise DID and asks for the invite modal.
  private func sendAuthMessage(myDid: String, scannedData: ScannedQrData) async throws {
    if let problem = try await waitForFlowConnection(from: myDid).scanError {
      keepLink()
      state.error = problem
      await discardDid?(myDid)
      return
    }

    guard try await !isKnownContact(myDid: myDid, scannedData: scannedData) else {
      await discardDid?(myDid)
      return
    }

    state.isSendingAuth = true
    let result: Result<String, any Error>
    do {
      // Down again on every exit, a cancel's included.
      defer { state.isSendingAuth = false }
      result = try await sendAuthMessageUseCase(myDid: myDid, contactDid: scannedData.did)
    }

    switch result {
    case .success:
      try await sendInviteMessage(myDid: myDid, scannedData: scannedData)
    case .failure:
      // No text: the failure's message can quote DIDs
      keepLink()
      state.error = .authSendFailed
      await discardDid?(myDid)
    }
  }

  /// Looks for a chat of this device in the set the scanned code's owner published. A set that
  /// cannot be read or names no chat is not an error: the invite modal follows. A match drops the
  /// scan: nothing is written or sent, and the app's modals show the chat.
  private func isKnownContact(myDid: String, scannedData: ScannedQrData) async throws -> Bool {
    state.isCheckingContact = true
    defer { state.isCheckingContact = false }
    guard
      let chat = try await recogniseCodeUseCase(
        codeDid: scannedData.did, nonce: scannedData.nonce, via: myDid)
    else { return false }
    log.info("[SENDER] The scanned code is a contact's - no invite")
    markCodeAnswered(scannedData.intake)
    state.scannedQrData = nil
    state.myDidForContact = nil
    state.scannedContactName = ""
    var verify: (@MainActor () async -> Void)?
    if scannedData.intake == .camera {
      let (conversationId, codeDid, nonce) = (
        chat.conversationId, scannedData.did, scannedData.nonce
      )
      verify = { [confirmInPersonUseCase] in
        _ = try? await confirmInPersonUseCase(
          conversationId: conversationId, codeDid: codeDid, nonce: nonce)
      }
    }
    showContactExists(chat.conversationId, chat.contactName, verify)
    return true
  }

  /// Remembers the camera code on screen as answered, for `answeredCode`.
  private func markCodeAnswered(_ intake: ScanIntake) {
    guard intake == .camera else { return }
    answeredCode = (state.scannedCode, currentTimeMillis())
  }

  /// After the AUTH, asks for the invite modal, which lets the user name the contact, filled in
  /// with the scanned name. The INVITE goes out from `onInviteCompleted(_:)`.
  private func sendInviteMessage(myDid: String, scannedData: ScannedQrData) async throws {
    if let problem = try await waitForFlowConnection(from: myDid).scanError {
      keepLink()
      state.error = problem
      return
    }

    state.isSendingInvite = true
    let profile: GetUserProfileUseCase.Result
    do {
      // Down again on every exit, a cancel's included.
      defer { state.isSendingInvite = false }
      profile = try await readUserProfile()
    }

    switch profile {
    case .success:
      markCodeAnswered(scannedData.intake)
      state.showInviteModal = true
      state.scannedContactName = scannedData.name
      log.debug("[SENDER] Showing the invite modal for the scanned contact")
    case .noUser:
      state.error = .noProfile
    }
  }

  /// My profile, where one that cannot be read is no profile: the flow ends with an error and
  /// nothing is written or sent. A cancellation is thrown on.
  private func readUserProfile() async throws -> GetUserProfileUseCase.Result {
    do {
      return try await getUserProfileUseCase()
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The type only, as above
      log.error("[SENDER] Profile could not be read: \(errorTypeName(error))")
      return .noUser
    }
  }

  /// The invite modal's Invite, with the name the user gave the contact: writes the PENDING
  /// conversation, then sends the INVITE.
  ///
  /// The PENDING conversation is written before the INVITE goes out. The INVITE-ACCEPT can only be
  /// matched to a row that already exists, and an accept that arrived before its row would be
  /// dropped for good, leaving the inviter ACTIVE and this side with nothing. So a row that cannot
  /// be created stops the flow before anything is sent, and a row whose INVITE could not be sent
  /// is deleted again: nothing will ever answer it. A cancel during the send keeps the row, as on
  /// Android: the INVITE may have left. So does an INVITE that was written and not confirmed
  /// (`SendUnconfirmedError`), and the flow ends as it does for a sent one.
  ///
  /// The returned job ends when the invite has been sent or has failed: the invite modal shows its
  /// progress until then.
  @discardableResult
  public func onInviteCompleted(_ contactName: String) -> Task<Void, Never> {
    let currentState = state
    return launchWithErrorHandling { [self] in
      guard let scannedData = currentState.scannedQrData,
        let myDid = currentState.myDidForContact
      else { return }

      switch try await readUserProfile() {
      case .success(let user):
        let myName = user.displayName
        let pendingRow = pendingConversation(
          peerDid: scannedData.did, myDid: myDid, myName: myName, contactName: contactName)

        // Hidden from the conversation list while PENDING.
        if case .failure(let failure) = try await createConversationUseCase(pendingRow) {
          // The type only: the error's text may carry what the row holds.
          log.error("[SENDER] Failed to create PENDING conversation: \(errorTypeName(failure))")
          state.error = .conversationCreateFailed
          return
        }
        log.info("[SENDER] PENDING conversation created")

        // What the scan keeps for verification; a failure there only leaves it unverifiable
        try await prepareScanVerificationUseCase(
          conversationId: pendingRow.id, intake: scannedData.intake, nonce: scannedData.nonce)

        log.info("[SENDER] Sending INVITE")
        let result = try await sendInviteMessageUseCase(
          myDid: myDid, contactDid: scannedData.did, nonce: scannedData.nonce,
          contactName: myName, keys: scannedData.keys)
        switch result {
        case .success:
          state.connectionFlowComplete = true
          state.showInviteModal = false
          state.scannedContactName = ""
          log.info("[SENDER] Invite sent successfully")
        case .failure(let failure) where failure is SendUnconfirmedError:
          // Written, and the mediator's answer did not come: the inviter may already have the
          // INVITE and accept it, and an accept that finds no PENDING row is dropped for good.
          // The row stays and the flow ends like a sent invite; if the INVITE never arrived, the
          // PENDING row expires like any unanswered one.
          state.connectionFlowComplete = true
          state.showInviteModal = false
          state.scannedContactName = ""
          log.warning("[SENDER] Invite written, not confirmed - the PENDING conversation stays")
        case .failure(let failure):
          // Nothing will answer an INVITE that never left, so its row goes too.
          if case .error(let errorType) = try await deleteConversationUseCase(pendingRow.id) {
            log.warning(
              "[SENDER] Could not remove the PENDING conversation of an unsent INVITE: \(errorType)"
            )
          }
          // No key from the mediator, or not the one the code names, is a code that is no longer
          // valid; a failure that may pass leaves Add usable
          if failure is PaymentRequiredError {
            // The paywall says it; Add stays usable for the next try
            state.error = await onNeedsSubscription() ? nil : .invitationSendFailed
          } else if let unavailable = failure as? InviteKeyUnavailableError, unavailable.permanent {
            state.error = .codeNoLongerValid
          } else {
            state.error = .invitationSendFailed
          }
        }
      case .noUser:
        state.error = .noProfile
      }
    }
  }

  private func pendingConversation(
    peerDid: String, myDid: String, myName: String, contactName: String
  ) -> Conversation {
    Conversation.pendingDirect(
      id: newConversationId(), peerDid: peerDid, myDid: myDid, myName: myName,
      contactName: contactName, now: currentTimeMillis())
  }

  /// The invite modal was handed to the app's modals, or closed.
  public func onInviteModalDismissed() {
    state.showInviteModal = false
    state.scannedContactName = ""
  }

  /// The tab has told the person the invite went out.
  public func onConnectionFlowAcknowledged() {
    state.connectionFlowComplete = false
  }

  public func onErrorDismissed() {
    state.error = nil
  }

  /// Stops scanning for a while, as while a modal is on screen.
  public func pauseScanning() {
    launchWithErrorHandling { [self] in
      _ = try await stopQrScanningUseCase(())
      state.isScanning = false
      log.debug("[SENDER] Camera scanning paused")
    }
  }

  /// Starts scanning again, as when the modals are gone, if the camera preview shows.
  public func resumeScanning() {
    if state.shouldShowCameraPreview {
      startScanning()
      log.debug("[SENDER] Camera scanning resumed")
    }
  }

  /// Marks scanning stopped, as once a valid code is read.
  public func stopScanning() {
    launchWithErrorHandling { [self] in
      _ = try await stopQrScanningUseCase(())
      state.isScanning = false
    }
  }

  /// Android's `onCleared()` stops scanning in a job of its own scope, which `clear()` has
  /// cancelled by then, so on both platforms it does nothing; the camera stops with the tab.
  public override func onCleared() {
    super.onCleared()
    // The kept attempt must not outlive the screen: its receive DID is advertised, and its claim
    // and code are in memory. A send in flight is left to end it.
    if !state.codeEntry.isSending { endAttempt(withdrawing: true) }
    stopScanning()
  }
}

extension AwaitInviteConnectionUseCase.Outcome {
  fileprivate var scanError: QrScanError? {
    switch self {
    case .connected: nil
    case .noNetwork: .noInternet
    case .unreachable: .noConnection
    }
  }

  fileprivate var codeProblem: CodeEntryProblem? {
    switch self {
    case .connected: nil
    case .noNetwork: .noInternet
    case .unreachable: .noConnection
    }
  }
}
