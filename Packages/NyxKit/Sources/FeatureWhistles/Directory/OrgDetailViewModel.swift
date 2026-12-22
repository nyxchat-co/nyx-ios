import NyxDomain
import NyxProtocol
import Observation

/// Where the organisation detail sends the user, for the composition root to carry out: the
/// `navigationHandler` calls of Android's view model.
public enum OrgDetailEvent: Sendable, Hashable {
  /// Opens the start-a-whistle form, once on the back stack (`launchSingleTop`):
  /// `Destinations.startWhistleRoute(orgId)`.
  case navigateToStartWhistle(orgId: String)
  /// Leaves the detail: `navigateUp()`.
  case navigateBack
}

/// One organisation, read out of the verified directory already on the device: nyx-android's
/// `OrgDetailViewModel`.
///
/// **This screen issues no network request of its own, and must not start doing so.** A
/// `GET /orgs/{id}` here would tell the mediator, at the moment the user opened this screen,
/// exactly which organisation their device is interested in — the linkage
/// `docs/protocols/whistles.md`, "Signed directory" and `docs/protocols/whistles.md`, "Signed
/// directory" exist to prevent. The whole list is fetched and verified as one document; picking one
/// entry out of it costs nothing and reveals nothing.
///
/// The single-entry re-fetch still happens, but inside the repository at open time, where the
/// request is indistinguishable from actually opening the whistle.
///
/// The organisation id is the route's argument (Android's `SavedStateHandle`); a blank one is a
/// failure from the start. What a handler changes before its job's first suspension it changes
/// inside the call, as Android's `Dispatchers.Main.immediate` runs a job up to there at once. The
/// screen starts as it first appears (`onAppear()`, Android's `init`).
@MainActor
@Observable
public final class OrgDetailViewModel: BaseViewModel {
  public private(set) var state = OrgDetailUiState()

  private let orgId: String
  private let observeOrgDirectoryUseCase: ObserveOrgDirectoryUseCase
  private let refreshOrgDirectoryUseCase: RefreshOrgDirectoryUseCase
  private let eventSource = ViewModelEvents<OrgDetailEvent>()

  /// Guards the one unforced revalidation this screen may trigger while the cache is empty.
  @ObservationIgnored private var directoryRequested = false
  /// Whether the screen has appeared, so the directory is being observed.
  @ObservationIgnored private var hasAppeared = false

  public init(
    orgId: String,
    observeOrgDirectoryUseCase: ObserveOrgDirectoryUseCase,
    refreshOrgDirectoryUseCase: RefreshOrgDirectoryUseCase,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.orgId = orgId
    self.observeOrgDirectoryUseCase = observeOrgDirectoryUseCase
    self.refreshOrgDirectoryUseCase = refreshOrgDirectoryUseCase
    super.init(logCategory: .whistles, globalErrorHandler: globalErrorHandler)
  }

  /// The screen's one-shot instructions. Each read subscribes anew; an event sent with no
  /// subscriber is dropped.
  public var events: AsyncStream<OrgDetailEvent> { eventSource.stream }

  /// The screen has appeared: fails a blank organisation id, or observes the directory, the first
  /// time, as Android's `init` does, and does nothing on later calls.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    if KotlinText.isBlank(orgId) {
      state.isLoading = false
      state.error = .generic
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
    // Nil means nothing has verified on this device yet, which is a loading state rather than a
    // missing organisation. Ask for the document once and keep the spinner up.
    guard let directory else {
      requestDirectory(force: false)
      return
    }

    guard let organization = directory.orgs.first(where: { KotlinText.equals($0.id, orgId) })
    else {
      // The entry was in the list the user tapped and is not in the list now — it was withdrawn,
      // or this build is looking at a different directory. Either way there is nothing verified
      // to render, and rendering a stale copy is the one thing that must not happen.
      log.warning("Organisation is absent from the verified directory")
      state.isLoading = false
      state.organization = nil
      state.error = .orgNotListed
      return
    }

    state.isLoading = false
    state.organization = OrgDetailUi(organization)
    state.error = nil
  }

  /// Revalidates the whole directory — never a single entry.
  ///
  /// A failure only takes over the screen when there is nothing to show; with an organisation
  /// already rendered, a failed revalidation changes nothing the user can act on.
  private func requestDirectory(force: Bool) {
    if !force && directoryRequested { return }
    directoryRequested = true

    launchWithErrorHandling { [self] in
      switch await refreshOrgDirectoryUseCase(force: force) {
      case .error(let error):
        log.warning("Directory refresh failed")
        if state.organization == nil {
          state.isLoading = false
          state.error = WhistleError(error)
        }
      case .success(let directory):
        // Fed through directly rather than waiting on the stream. A 304, or a byte identical
        // document, leaves the cache holding an equal value, which emits nothing — and the
        // spinner this retry raised would never come down.
        onDirectory(directory)
      case .loading:
        break
      }
    }
  }

  public func onRetry() {
    guard !KotlinText.isBlank(orgId) else { return }
    state.isLoading = true
    state.error = nil
    requestDirectory(force: true)
  }

  /// Opens the form. The organisation is re-fetched and its DID re-checked inside
  /// `OpenWhistleUseCase`, so a disabled button here is a courtesy rather than the check that
  /// matters.
  public func onStartWhistleClicked() {
    guard state.canStartWhistle, !KotlinText.isBlank(orgId) else { return }
    eventSource.send(.navigateToStartWhistle(orgId: orgId))
  }

  /// A policy or website link was tapped.
  ///
  /// Nothing is opened yet: following it leaves the app and hands the organisation's own server
  /// the source's IP address, which is exactly the kind of thing a whistle is trying not to give
  /// away. The dialog states that before the browser ever starts.
  ///
  /// Non-https URLs are dropped rather than confirmed — the directory only ever publishes https,
  /// so anything else is a malformed entry, not a user choice.
  public func onLinkClicked(_ url: String) {
    guard ExternalLink.httpsOnly(url) != nil else {
      log.warning("Refusing a directory link that is not https")
      return
    }
    state.pendingLinkUrl = url
  }

  public func onLinkDismissed() {
    state.pendingLinkUrl = nil
  }

  public func onBackClicked() {
    eventSource.send(.navigateBack)
  }
}
