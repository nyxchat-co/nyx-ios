import CoreGraphics
import NyxDesignSystem
import NyxDomain
import Observation

/// What the "This is a linked device" screen shows: nyx-android's `LinkJoinUiState`.
public struct LinkJoinUiState: Sendable {
  public var step: JoinStep = .idle
  public var qr: CGImage?
  public var codeFailed = false
  /// A join ended before it was complete, and the code on show is for the next one.
  public var startedOver = false
  /// Where the messages of the account are, once the join is `JoinStep.done`.
  public var history: HistoryState?

  /// Whether the person may go on without the messages: they come by themselves, and a transfer
  /// at hand is not cut short.
  public var canGoOn: Bool {
    history == .waiting || history == .failed || history == .receiving || isLeftToPerson
  }

  /// Nothing follows until the person asks for the messages.
  var isLeftToPerson: Bool { history == .needsTap || history == .noSpace }

  public init() {}
}

/// One-shot requests to the screen.
public enum LinkJoinEvent: Sendable, Equatable {
  case goHome
  case goWelcome
}

/// Onboarding, after the PIN: this device shows the code the main device scans, then waits for the
/// account to arrive.
@MainActor
@Observable
public final class LinkJoinViewModel: BaseViewModel {
  static let qrSizePixels = 768

  public private(set) var state = LinkJoinUiState()

  @ObservationIgnored public let events = ViewModelEvents<LinkJoinEvent>()

  @ObservationIgnored private let join: any JoinFlow
  @ObservationIgnored private let progress: JoinProgress
  @ObservationIgnored private let qrRenderer: any QrCodeRenderer
  @ObservationIgnored private let setupCompletion: any SetupCompletionHandling
  @ObservationIgnored private let flow: RestoreFlowStore
  @ObservationIgnored private let owed: any HistoryWatching
  @ObservationIgnored private var historyJob: Task<Void, Never>?
  @ObservationIgnored private var history: HistoryState?
  @ObservationIgnored private var gone = false
  /// The screen is on display with the app in front: only then is it the person who waits.
  @ObservationIgnored private var onDisplay = true
  @ObservationIgnored private var inForeground = true
  @ObservationIgnored private let prepare: @Sendable () async throws -> Void
  @ObservationIgnored private var stepJob: Task<Void, Never>?
  @ObservationIgnored private var finished = false
  @ObservationIgnored private var sessionOpened: Bool
  @ObservationIgnored private var renewal: Task<Void, Never>?
  @ObservationIgnored private let sleeper: any Clock<Duration>

  /// - Parameter prepare: opens the session's database, which the join writes and which is not
  ///   open yet this early in onboarding.
  /// - Parameter sessionOpen: the session is open already, as after the login that leads here
  ///   again.
  public init(
    join: any JoinFlow, progress: JoinProgress, qrRenderer: any QrCodeRenderer,
    setupCompletion: any SetupCompletionHandling, flow: RestoreFlowStore,
    history: any HistoryWatching,
    prepare: @escaping @Sendable () async throws -> Void, sessionOpen: Bool = false,
    sleeper: any Clock<Duration> = ContinuousClock(),
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.sleeper = sleeper
    self.sessionOpened = sessionOpen
    self.join = join
    self.progress = progress
    self.qrRenderer = qrRenderer
    self.setupCompletion = setupCompletion
    self.flow = flow
    owed = history
    self.prepare = prepare
    super.init(logCategory: .backup, globalErrorHandler: globalErrorHandler)
  }

  /// Starts following the join and shows the first code. Called once, when the screen appears.
  public func start() {
    onDisplay = true
    guard stepJob == nil else {
      // Back on the screen
      followHistory()
      return
    }
    // After a restart the login leads here, past the choice on Welcome
    if flow.mode == nil { flow.choose(.linkDevice) }
    // A lock and its PIN bring a new screen to a join that went on meanwhile
    let found = progress.step
    stepJob = launchWithErrorHandling { [self] in
      for await step in progress.observe() {
        state.startedOver =
          step == .failed || step == .startingOver || state.startedOver && !step.arriving
        state.step = step
        followHistory()
        switch step {
        case .done: flow.clear()
        // A join that failed for nothing the person can put right goes on with a new code
        case .failed where !finished: showCode()
        default: break
        }
      }
    }
    historyJob = launchWithErrorHandling { [self] in
      for await value in owed.observeHistoryState() {
        history = value
        followHistory()
      }
    }
    if !found.arriving, found != .failed, found != .done { showCode() }
  }

  /// The screen is off display: nobody waits for the messages on it.
  public func onScreenGone() {
    onDisplay = false
    owed.setAwaited(false)
  }

  /// The app left the foreground, or came back to it.
  public func onForegroundChanged(_ front: Bool) {
    inForeground = front
    followHistory()
  }

  /// Try again, where the messages are not tried for by themselves.
  public func onMessagesClicked() {
    owed.tryNow()
  }

  /// Into the app without the messages; they go on coming by themselves.
  public func onLaterClicked() {
    goHome()
  }

  /// The join goes on to the messages by itself, and the app opens once they are here.
  private func followHistory() {
    let done = state.step == .done
    state.history = done ? history : nil
    owed.setAwaited(done && !gone && onDisplay && inForeground)
    if done && history == .settled { goHome() }
  }

  /// A new code, after a failed join or a code that could not be made.
  public func showCode() {
    renewal?.cancel()
    state.qr = nil
    state.codeFailed = false
    launchWithErrorHandling { [self] in
      var text: String?
      do {
        if !sessionOpened {
          try await setupCompletion.onSetupCompleted()
          sessionOpened = true
        }
        try await prepare()
        text = await join.showCode()
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        text = nil
      }

      if text != nil {
        // The picture the main device scans is never one that has lapsed
        renewal = Task { [self, sleeper] in
          let jitter = Duration.milliseconds(Int64.random(in: 0..<60_000))
          guard (try? await sleeper.sleep(for: LinkCodec.renew - jitter)) != nil else { return }
          if progress.step == .showingCode { showCode() }
        }
      }
      if let text, let image = try? qrRenderer.render(content: text, sizePixels: Self.qrSizePixels)
      {
        state.qr = image
      } else {
        // A join that is being undone has no code to show, and nothing failed
        state.codeFailed = progress.step != .startingOver
      }
    }
  }

  /// Gives up the join, once: a second tap would end the session of the next setup.
  public func onCancelClicked() {
    // A join that is complete has nothing to cancel; one that is being undone needs the session,
    // and ends in Welcome by itself
    guard !finished, progress.step != .done, progress.step != .startingOver else { return }
    finished = true
    renewal?.cancel()
    launchWithErrorHandling { [self] in
      await join.cancel()
      // The cancel came as the account was being filed, and is an undo now
      if progress.step == .startingOver {
        finished = false
        return
      }
      await setupCompletion.onSetupAbandoned()
      sessionOpened = false
      flow.clear()
      events.send(.goWelcome)
    }
  }

  private func goHome() {
    guard !gone, !finished else { return }
    gone = true
    owed.setAwaited(false)
    flow.clear()
    events.send(.goHome)
  }
}
