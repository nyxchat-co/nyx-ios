import NyxDomain
import NyxL10n
import NyxProtocol
import Observation

/// Where the form sends the user, for the composition root to carry out: the `navigationHandler`
/// calls of Android's view model.
public enum StartWhistleEvent: Sendable, Hashable {
  /// Opens the new whistle's conversation and drops the directory, the detail and the form from
  /// the back stack (`popUpTo(ORG_DIRECTORY) { inclusive = true }`, `launchSingleTop`), so backing
  /// out of the conversation returns to the Whistles tab: `Destinations.chatRoute(conversationId)`.
  case navigateToChat(conversationId: String)
  /// Leaves the form: `navigateUp()`.
  case navigateBack
}

/// The form that opens a whistle.
///
/// Deliberately thin on inputs: an organisation id, some text, and an optional language tag.
/// Every additional field would be another thing the organisation, or the mediator, could use to
/// narrow down who wrote it — so `docs/protocols/whistles.md`, "Handshake messages" puts nothing
/// else in the message, and this screen has nothing else to put there.
///
/// Like the detail screen, it reads the organisation out of the verified directory already on the
/// device and issues no request of its own; a `GET /orgs/{id}` from here would announce to the
/// mediator which organisation this device is about to whistle to, *before* it does
/// (`docs/protocols/whistles.md`, "Signed directory").
///
/// **The draft is held in memory only.** Nothing here writes it to state restoration or any other
/// store outside the encrypted database, where the one thing this screen handles — an unsent
/// account of what someone is about to report — would sit in the clear. Losing a draft when the
/// system ends the app is the better failure.
///
/// The organisation id is the route's argument (Android's `SavedStateHandle`); a blank one is a
/// failure from the start. What a handler changes before its job's first suspension it changes
/// inside the call, as Android's `Dispatchers.Main.immediate` runs a job up to there at once. The
/// screen starts as it first appears (`onAppear()`, Android's `init`).
@MainActor
@Observable
public final class StartWhistleViewModel: BaseViewModel {
  public private(set) var state = StartWhistleUiState()

  private let orgId: String
  private let observeOrgDirectoryUseCase: ObserveOrgDirectoryUseCase
  private let refreshOrgDirectoryUseCase: RefreshOrgDirectoryUseCase
  private let openWhistleUseCase: OpenWhistleUseCase
  private let observeUpdateRequired: @Sendable () -> AsyncStream<UpdateRequired?>
  private let eventSource = ViewModelEvents<StartWhistleEvent>()

  /// Guards the one unforced revalidation this screen may trigger while the cache is empty.
  @ObservationIgnored private var directoryRequested = false
  /// Whether the screen has appeared, so the directory is being observed.
  @ObservationIgnored private var hasAppeared = false

  public init(
    orgId: String,
    observeOrgDirectoryUseCase: ObserveOrgDirectoryUseCase,
    refreshOrgDirectoryUseCase: RefreshOrgDirectoryUseCase,
    openWhistleUseCase: OpenWhistleUseCase,
    observeUpdateRequired: @escaping @Sendable () -> AsyncStream<UpdateRequired?> = {
      AsyncStream { $0.finish() }
    },
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.orgId = orgId
    self.observeOrgDirectoryUseCase = observeOrgDirectoryUseCase
    self.refreshOrgDirectoryUseCase = refreshOrgDirectoryUseCase
    self.openWhistleUseCase = openWhistleUseCase
    self.observeUpdateRequired = observeUpdateRequired
    super.init(logCategory: .whistles, globalErrorHandler: globalErrorHandler)
  }

  /// The form's one-shot instructions. Each read subscribes anew; an event sent with no
  /// subscriber is dropped.
  public var events: AsyncStream<StartWhistleEvent> { eventSource.stream }

  /// The screen has appeared: fails a blank organisation id, or observes the directory, the first
  /// time, as Android's `init` does, and does nothing on later calls.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    launchWithErrorHandling(showGlobalBanner: false) { [self] in
      for await required in observeUpdateRequired() { state.updateRequired = required != nil }
    }
    if KotlinText.isBlank(orgId) {
      state.isLoadingOrganization = false
      state.loadError = .generic
    } else {
      observeDirectory()
    }
  }

  private func observeDirectory() {
    launchWithErrorHandling { [self] in
      for await directory in observeOrgDirectoryUseCase() {
        onDirectory(directory)
      }
    }
  }

  private func onDirectory(_ directory: OrgDirectory?) {
    guard let directory else {
      requestDirectory(force: false)
      return
    }

    guard let organization = directory.orgs.first(where: { KotlinText.equals($0.id, orgId) })
    else {
      log.warning("Organisation is absent from the verified directory")
      state.isLoadingOrganization = false
      state.organizationDid = ""
      state.organizationActive = false
      state.loadError = .orgNotListed
      return
    }

    state.isLoadingOrganization = false
    state.organizationName = organization.name
    state.organizationDid = organization.did
    state.organizationActive = organization.active
    state.loadError = nil
  }

  private func requestDirectory(force: Bool) {
    if !force && directoryRequested { return }
    directoryRequested = true

    launchWithErrorHandling { [self] in
      switch await refreshOrgDirectoryUseCase(force: force) {
      case .error(let error):
        log.warning("Directory refresh failed")
        if KotlinText.isBlank(state.organizationDid) {
          state.isLoadingOrganization = false
          state.loadError = WhistleError(error)
        }
      case .success(let directory):
        // Fed through directly: an unchanged document leaves the cache holding an equal value,
        // which emits nothing, and the retry spinner would hang forever waiting for it.
        onDirectory(directory)
      case .loading:
        break
      }
    }
  }

  public func onRetryLoad() {
    guard !KotlinText.isBlank(orgId) else { return }
    state.isLoadingOrganization = true
    state.loadError = nil
    requestDirectory(force: true)
  }

  /// Typing clears whatever the last attempt complained about — the message on screen should
  /// describe what is there now, not what was there when Send was last pressed.
  public func onMessageChanged(_ message: String) {
    state.message = message
    state.validation = nil
    state.sendError = nil
  }

  /// Validates locally, then hands off.
  ///
  /// The same two checks live in `OpenWhistleUseCase`; repeating them here is what lets the form
  /// say which field is wrong instead of surfacing a generic failure. Both measure the draft as
  /// `MessageText.sendable` leaves it, U+0000 removed and then trimmed, so a draft of nothing but
  /// U+0000 and whitespace is `empty` here and U+0000 never leaves the device.
  public func onSendClicked() {
    let current = state
    if current.isSending || current.updateRequired { return }

    let message = MessageText.sendable(current.message)
    let validation: StartWhistleValidation? =
      if message.isEmpty {
        .empty
      } else if KotlinText.length(message) > OpenWhistleUseCase.maxFirstMessageLength {
        .tooLong
      } else {
        nil
      }
    if let validation {
      state.validation = validation
      state.sendError = nil
      return
    }

    if !current.organizationActive || KotlinText.isBlank(current.organizationDid) {
      state.sendError = .orgInactive
      return
    }

    state.isSending = true
    state.sendError = nil
    state.validation = nil

    launchWithErrorHandling { [self] in
      // expectedDid pins the whistle to the entry the user actually read. The repository
      // re-fetches and refuses to open if the DID has moved underneath us, so a directory swapped
      // between browsing and sending cannot silently redirect the whistle.
      let result = await openWhistleUseCase(
        orgId: orgId,
        expectedDid: current.organizationDid,
        firstMessage: message
      )

      switch result {
      case .success(let conversationId):
        onWhistleOpened(conversationId)
      case .error(let error):
        // No organisation id and no message content: this log line runs on the exact path where
        // either would be the most damaging thing in the log.
        log.warning("Opening the whistle failed")
        state.isSending = false
        let whistleError = WhistleError(error)
        state.sendError = whistleError
        // The entry moved underneath the form: pull the fresh one so the screen shows it and the
        // next Send pins to its DID. The draft stays as typed.
        if whistleError == .entryChanged { requestDirectory(force: true) }
      case .loading:
        state.isSending = true
      }
    }
  }

  /// The whistle exists now, so the three screens that led here leave the back stack: backing out
  /// of the conversation returns to the Whistles tab, not to the form that would open a second
  /// whistle to the same organisation.
  ///
  /// The draft is dropped at the same time — it has been sent, and keeping a second copy of it in
  /// memory serves nothing.
  private func onWhistleOpened(_ conversationId: String) {
    state.isSending = false
    state.message = ""

    eventSource.send(.navigateToChat(conversationId: conversationId))
  }

  public func onBackClicked() {
    eventSource.send(.navigateBack)
  }
}
