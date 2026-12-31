import Foundation
import NyxDomain
import NyxProtocol
import Observation

/// The Generate code tab's logic.
///
/// It generates the invite QR code as the tab first appears, once per view model, waiting for the
/// mediator connection; a code that could not be made for want of it is made once it is up.
/// Refresh generates a new one. The code is made by
/// `GenerateInviteQrCodeWithRetryUseCase`, which advertises a fresh DID to the mediator, with the
/// user's display name. A failure goes to the app-wide banner through `QrErrorProvider`, as a
/// string of the catalog: the banner never shows a failure's text.
///
/// The invite is shared as a link, made from the payload the state
/// keeps in memory. The code is marked as exported first and leaves only once the mark
/// is written: a code that is marked is never taken for one only a device in front of this screen
/// could hold (`MarkInviteExportedUseCase`). A screenshot of the code marks it the same way, as
/// Android's `FLAG_SECURE` has no counterpart here.
///
/// Nothing runs as the view model is made: the tab calls `onAppear()`, which starts following the
/// connection and the first generation, where Android starts in `init`.
@MainActor
@Observable
public final class QrGenerateViewModel: BaseViewModel {
  /// The longest DID shown whole, in UTF-16 code units; a longer one is shortened.
  static let displayDidMaxLength = 35
  /// How many code units of a shortened DID's start are shown.
  static let displayDidHead = 20
  /// How many code units of a shortened DID's end are shown.
  static let displayDidTail = 8

  public private(set) var state = QrGenerateUiState()

  private let generateInviteQrCodeWithRetryUseCase:
    any UseCase<String, GenerateInviteQrCodeWithRetryUseCase.Result>
  private let getUserProfileUseCase: any NoParamsUseCase<GetUserProfileUseCase.Result>
  private let observeWebSocketConnectionUseCase: any NoParamsSyncUseCase<AsyncStream<Bool>>
  private let awaitInviteConnection: AwaitInviteConnectionUseCase
  private let qrErrorProvider: any QrErrorProvider
  private let markInviteExportedUseCase: MarkInviteExportedUseCase
  private let createInviteCodeUseCase: CreateInviteCodeUseCase
  private let revokeInviteCodeUseCase: RevokeInviteCodeUseCase
  private let mailboxMode: @MainActor () -> Bool
  private let knownFree: @Sendable () async -> Bool
  private let knownFreeChanges: @Sendable () -> AsyncStream<Void>

  @ObservationIgnored private var hasAttemptedGeneration = false
  @ObservationIgnored private var hasAppeared = false

  public init(
    generateInviteQrCodeWithRetryUseCase:
      any UseCase<String, GenerateInviteQrCodeWithRetryUseCase.Result>,
    getUserProfileUseCase: any NoParamsUseCase<GetUserProfileUseCase.Result>,
    observeWebSocketConnectionUseCase: any NoParamsSyncUseCase<AsyncStream<Bool>>,
    awaitInviteConnection: AwaitInviteConnectionUseCase,
    qrErrorProvider: any QrErrorProvider,
    markInviteExportedUseCase: MarkInviteExportedUseCase,
    createInviteCodeUseCase: CreateInviteCodeUseCase,
    revokeInviteCodeUseCase: RevokeInviteCodeUseCase,
    mailboxMode: @escaping @MainActor () -> Bool = { false },
    knownFree: @escaping @Sendable () async -> Bool = { false },
    knownFreeChanges: @escaping @Sendable () -> AsyncStream<Void> = {
      AsyncStream { $0.finish() }
    },
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.mailboxMode = mailboxMode
    self.knownFree = knownFree
    self.knownFreeChanges = knownFreeChanges
    self.generateInviteQrCodeWithRetryUseCase = generateInviteQrCodeWithRetryUseCase
    self.getUserProfileUseCase = getUserProfileUseCase
    self.observeWebSocketConnectionUseCase = observeWebSocketConnectionUseCase
    self.awaitInviteConnection = awaitInviteConnection
    self.qrErrorProvider = qrErrorProvider
    self.markInviteExportedUseCase = markInviteExportedUseCase
    self.createInviteCodeUseCase = createInviteCodeUseCase
    self.revokeInviteCodeUseCase = revokeInviteCodeUseCase
    super.init(logCategory: .contacts, globalErrorHandler: globalErrorHandler)
  }

  /// Whether this account's own subscription state says it is free; false while that is unknown.
  /// It reads nothing of whoever scans the code.
  public func isKnownFree() async -> Bool { await knownFree() }

  /// Yields when the subscription may have changed, so the answer is read again.
  public func subscriptionChanges() -> AsyncStream<Void> { knownFreeChanges() }

  /// Starts following the mediator connection and generates the QR code, the first time the tab
  /// appears.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    hasAttemptedGeneration = true
    launchWithErrorHandling { [self] in
      for await isConnected in try observeWebSocketConnectionUseCase() {
        state.isWebSocketConnected = isConnected

        // A code that could not be made for want of a connection is made once there is one
        if isConnected && !hasAttemptedGeneration {
          hasAttemptedGeneration = true
          generateDidAndQrCode()
        }
      }
    }
    // Waits for the connection itself, and the screen says it is connecting meanwhile
    generateDidAndQrCode()
  }

  /// Generates the invite QR code: the user's profile for the name, then the code with its
  /// retries, which advertise the DID it carries and wait for the mediator's ACK.
  ///
  /// It waits for the mediator connection first; when that does not come, nothing is generated and
  /// the banner says which of the two it is, no network or no connection over it. The loading flags
  /// are set before the job starts, as Android's first lines run at once on
  /// `Dispatchers.Main.immediate`; a call while one waits does nothing, and one while a generation
  /// runs starts a second, as on Android.
  ///
  /// Then a one-time word code is made beside it as an invite of its own. Opening the screen makes
  /// one and revokes nothing, so a code already posted stays takeable; `revokingShown`, a refresh,
  /// revokes the code shown last first. `replaceWordCode` false keeps the code on screen, for a QR
  /// code that was burned alone.
  public func generateDidAndQrCode(replaceWordCode: Bool = true, revokingShown: Bool = false) {
    guard !state.isConnecting else { return }

    state.isLoading = true
    state.isGeneratingDid = true
    state.showSuccessMessage = false
    // Held from the start, so a second refresh cannot begin while the first one's code is not made
    if replaceWordCode { state.isGeneratingCode = true }

    launchWithErrorHandling { [self] in
      do {
        let connection = try await awaitInviteConnection { state.isConnecting = $0 }
        if connection != .connected {
          clearLoading()
          hasAttemptedGeneration = !state.qrData.isEmpty
          qrErrorProvider.showQrError(
            .resource(connection == .noNetwork ? .errorNoInternet : .errorNeedsConnection))
          return
        }
        // Before the QR code, so a refresh ends the code shown even when the QR code is not made
        if replaceWordCode && revokingShown { await revokeInviteCodeUseCase() }
        switch try await getUserProfileUseCase() {
        case .success(let user):
          state.isGeneratingDid = false
          state.isGeneratingQrCode = true
          // The code's mailbox is made inside this step, over its own Tor connection: it takes a
          // while, and the screen says so
          state.isPreparingMailbox = mailboxMode()
          defer { state.isPreparingMailbox = false }

          switch try await generateInviteQrCodeWithRetryUseCase(user.displayName) {
          case .success(let qrCode, let qrData):
            // The DID from the QR data, for display.
            let displayDid = Self.extractDid(fromQrData: qrData)

            state.isLoading = false
            state.isGeneratingQrCode = false
            state.qrCodeImage = qrCode
            state.qrData = qrData
            state.generatedDid = displayDid
            state.displayDid = Self.formatDidForDisplay(displayDid)
            state.showSuccessMessage = true
            if replaceWordCode { await replaceCode() }
          case .needsConnection:
            state.isLoading = false
            state.isGeneratingQrCode = false
            state.isGeneratingCode = false
            qrErrorProvider.showQrError(.resource(.errorNeedsConnection))
          case .mainOnly:
            state.isLoading = false
            state.isGeneratingQrCode = false
            state.isGeneratingCode = false
            qrErrorProvider.showQrError(.resource(.maximumFromMainDevice))
          case .error(_, let attemptsUsed):
            state.isLoading = false
            state.isGeneratingQrCode = false
            state.isGeneratingCode = false
            // The failure's type is for diagnostics only and is never shown
            qrErrorProvider.showQrError(
              .resource(.inviteErrorQrGenerationFailed, formatArgs: [attemptsUsed]))
          }
        case .noUser:
          state.isLoading = false
          state.isGeneratingDid = false
          state.isGeneratingCode = false
          qrErrorProvider.showQrError(.resource(.qrGenerateErrorNoProfile))
        }
      } catch let cancellation as CancellationError {
        // The tab went for good: the flags go back, with no banner, where Android's catch of
        // every Throwable would show one. The lock ends the wait too, and the screen may be back
        // after the PIN.
        clearLoading()
        hasAttemptedGeneration = !state.qrData.isEmpty
        throw cancellation
      } catch {
        clearLoading()
        // Generic copy: the failure's text can quote DIDs
        log.error("QR generation failed: \(errorTypeName(error))")
        qrErrorProvider.showQrError(.resource(.errorUnknownError))
      }
    }
  }

  /// Makes a new one-time code. A refresh has revoked the code shown last before (its slot dropped,
  /// its DID withdrawn; the repository knows it by the id it recorded). A
  /// failure leaves no code and a line saying so; the refresh button tries again. At the most live
  /// codes the mediator allows, with none to revoke, the line says to try later.
  private func replaceCode() async {
    state.wordCode = []
    state.codeNonce = nil
    state.isGeneratingCode = true
    state.codeFailed = false
    state.codeLimited = false
    switch await createInviteCodeUseCase() {
    case .made(let made):
      state.wordCode = made.words
      state.codeNonce = made.nonce
    case .limitReached:
      state.codeLimited = true
    case .failed:
      state.codeFailed = true
    }
    state.isGeneratingCode = false
  }

  /// "Share link": marks the code as exported, then puts its link in the state for the share sheet.
  public func onShareLink() {
    guard let qrData = beginShare() else { return }
    launchWithErrorHandling { [self] in
      defer { state.isPreparingShare = false }
      if await markInviteExportedUseCase(qrData) {
        state.linkToShare = InviteLinkCodec.encode(qrData)
      } else {
        qrErrorProvider.showQrError(.resource(.errorUnknownError))
      }
    }
  }

  /// The share sheet was started for `state.linkToShare`.
  public func onLinkShareHandled() {
    state.linkToShare = nil
  }

  /// The code a share starts from, or nil when there is none or another share is being prepared;
  /// the flag is set before the job starts.
  private func beginShare() -> String? {
    guard !state.qrData.isEmpty, !state.isPreparingShare else { return nil }
    state.isPreparingShare = true
    return state.qrData
  }

  /// The system took a screenshot while the Generate code tab was up: the code on it is out of this
  /// device's sight, so it is marked as exported. The screenshot cannot be refused, so the mark is
  /// made after it, before anyone could have sent it on.
  func onScreenshotTaken() {
    guard state.shouldShowQrCode else { return }
    let qrData = state.qrData
    launchWithErrorHandling { [self] in
      _ = await markInviteExportedUseCase(qrData)
    }
  }

  /// Refresh: generates a new DID and QR code, and a new one-time code in place of the last. Does
  /// nothing while a code is being made.
  public func onRefreshCode() {
    guard !state.isGeneratingCode else { return }
    generateDidAndQrCode(revokingShown: true)
  }

  private func clearLoading() {
    state.isLoading = false
    state.isGeneratingDid = false
    state.isGeneratingQrCode = false
    state.isPreparingMailbox = false
    state.isGeneratingCode = false
  }

  /// `did` shortened to its first 20 and last 8 UTF-16 code units, with `...` between, when it is
  /// longer than 35; whole otherwise.
  static func formatDidForDisplay(_ did: String) -> String {
    let units = Array(did.utf16)
    guard units.count > displayDidMaxLength else { return did }
    let head = String(decoding: units.prefix(displayDidHead), as: UTF16.self)
    let tail = String(decoding: units.suffix(displayDidTail), as: UTF16.self)
    return "\(head)...\(tail)"
  }

  /// The `did` of the QR data, `{"did": "…", "nonce": "…", "name": "…"}`, or empty when the data
  /// is not such an object.
  static func extractDid(fromQrData qrData: String) -> String {
    guard let payload = try? InviteQrPayload(parsing: qrData) else { return "" }
    return payload.optString("did", fallback: "")
  }
}
