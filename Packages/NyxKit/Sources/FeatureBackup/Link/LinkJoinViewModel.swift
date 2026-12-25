import CoreGraphics
import NyxDesignSystem
import NyxDomain
import Observation

/// What the "This is a linked device" screen shows: nyx-android's `LinkJoinUiState`.
public struct LinkJoinUiState: Sendable {
  public var step: JoinStep = .idle
  public var qr: CGImage?
  public var codeFailed = false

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
  @ObservationIgnored private let prepare: @Sendable () async throws -> Void
  @ObservationIgnored private var stepJob: Task<Void, Never>?
  @ObservationIgnored private var finished = false
  @ObservationIgnored private var sessionOpened = false
  @ObservationIgnored private var renewal: Task<Void, Never>?
  @ObservationIgnored private let sleeper: any Clock<Duration>

  /// - Parameter prepare: opens the session's database, which the join writes and which is not
  ///   open yet this early in onboarding.
  public init(
    join: any JoinFlow, progress: JoinProgress, qrRenderer: any QrCodeRenderer,
    setupCompletion: any SetupCompletionHandling, flow: RestoreFlowStore,
    prepare: @escaping @Sendable () async throws -> Void,
    sleeper: any Clock<Duration> = ContinuousClock(),
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.sleeper = sleeper
    self.join = join
    self.progress = progress
    self.qrRenderer = qrRenderer
    self.setupCompletion = setupCompletion
    self.flow = flow
    self.prepare = prepare
    super.init(logCategory: .backup, globalErrorHandler: globalErrorHandler)
  }

  /// Starts following the join and shows the first code. Called once, when the screen appears.
  public func start() {
    guard stepJob == nil else { return }
    stepJob = launchWithErrorHandling { [self] in
      for await step in progress.observe() {
        state.step = step
        if step == .done { open() }
      }
    }
    showCode()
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
        state.codeFailed = true
      }
    }
  }

  /// Gives up the join, once: a second tap would end the session of the next setup.
  public func onCancelClicked() {
    guard !finished else { return }
    finished = true
    renewal?.cancel()
    launchWithErrorHandling { [self] in
      await join.cancel()
      await setupCompletion.onSetupAbandoned()
      sessionOpened = false
      flow.clear()
      events.send(.goWelcome)
    }
  }

  private func open() {
    guard !finished else { return }
    finished = true
    flow.clear()
    events.send(.goHome)
  }
}
