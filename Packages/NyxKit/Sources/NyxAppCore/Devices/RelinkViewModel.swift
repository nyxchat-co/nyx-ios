import NyxDesignSystem
import NyxDomain
import NyxFoundation
import Observation

/// An account that is at maximum already and has a device linked below it: the person is asked once
/// to unlink it. nyx-android's `RelinkViewModel`. A yes asks for the PIN, as Remove does; "Not now"
/// keeps the device, which is not asked about again. Closing the sheet any other way answers
/// nothing: it asks again when the session next opens. As the sheet comes unasked, it takes no tap
/// in its first moment in front.
@MainActor
@Observable
public final class RelinkViewModel {
  /// The devices the sheet names; empty while there is nothing to ask, before the PIN and while the
  /// level changes.
  public var asked: [RelinkDevice] {
    isOpen && !switching
      ? found.filter { !answered.contains($0.id) && !closed.contains($0.id) } : []
  }

  /// The PIN prompt in front of the unlink.
  @ObservationIgnored public let stepUp: PinStepUpPrompt

  private var found: [RelinkDevice] = []
  private var answered: Set<String> = []
  private var closed: Set<String> = []
  private var isOpen = false
  private var switching = false

  @ObservationIgnored private let sessionOpen: @Sendable () -> AsyncStream<Bool>
  @ObservationIgnored private let levels: @Sendable () -> AsyncStream<PrivacyLevel>
  @ObservationIgnored private let changing: @Sendable () -> AsyncStream<Bool>
  @ObservationIgnored private let unasked: @Sendable () async throws -> [RelinkDevice]
  @ObservationIgnored private let keep: @Sendable ([String]) async throws -> Void
  @ObservationIgnored private let unlink: @Sendable ([String]) async -> Void
  @ObservationIgnored private let log = NyxLog(.settings)
  /// How long ago the sheet came to the front; nil before it did.
  @ObservationIgnored private var shownFor: (() -> Duration)?
  /// Takes the time now, and answers how long ago that was.
  @ObservationIgnored private let stopwatch: () -> () -> Duration

  /// `unasked` and `keep` are asked only while the session is open: they read its database.
  public init<C: Clock>(
    sessionOpen: @escaping @Sendable () -> AsyncStream<Bool>,
    levels: @escaping @Sendable () -> AsyncStream<PrivacyLevel>,
    changing: @escaping @Sendable () -> AsyncStream<Bool>,
    unasked: @escaping @Sendable () async throws -> [RelinkDevice],
    keep: @escaping @Sendable ([String]) async throws -> Void,
    unlink: @escaping @Sendable ([String]) async -> Void,
    pinStepUp: PinStepUp,
    clock: C = ContinuousClock()
  ) where C.Duration == Duration {
    stopwatch = {
      let start = clock.now
      return { start.duration(to: clock.now) }
    }
    self.sessionOpen = sessionOpen
    self.levels = levels
    self.changing = changing
    self.unasked = unasked
    self.keep = keep
    self.unlink = unlink
    stepUp = pinStepUp.prompt()
  }

  /// Looks again whenever the session opens, the level changes or a change of it ends, for as long
  /// as the caller runs: the root view's `.task`.
  public func observe() async {
    await withTaskGroup(of: Void.self) { group in
      group.addTask { [self, sessionOpen] in
        for await open in sessionOpen() { await opened(open) }
      }
      group.addTask { [self, levels] in
        for await _ in levels() { await look() }
      }
      group.addTask { [self, changing] in
        for await busy in changing() { await changed(busy) }
      }
    }
  }

  private func opened(_ open: Bool) async {
    isOpen = open
    // What was read and answered belongs to the session that ends
    guard open else {
      found = []
      answered = []
      closed = []
      return
    }
    await look()
  }

  private func changed(_ busy: Bool) async {
    switching = busy
    if !busy { await look() }
  }

  private func look() async {
    guard isOpen else { return }
    do {
      let devices = try await unasked()
      if isOpen { found = devices }
    } catch {
      log.warning("The linked devices were not read: \(errorTypeName(error))")
    }
  }

  /// The sheet came on screen, or a system controller is over it: its dead time starts over.
  public func onShown() { shownFor = stopwatch() }

  /// A tap in the first moment in front was meant for what was there before.
  private var takesTouches: Bool {
    guard let shownFor else { return false }
    return shownFor() >= AppConstants.Mediator.standardOfferDeadTime
  }

  /// A tap beside the sheet, or a swipe: away until the session next opens.
  public func onDismiss() {
    guard takesTouches else { return }
    closed.formUnion(asked.map(\.id))
  }

  public func onUnlink() {
    guard takesTouches else { return }
    let ids = asked.map(\.id)
    guard !ids.isEmpty else { return }
    stepUp.require { [self] in
      answered.formUnion(ids)
      // Past the sheet: leaving it does not cut the unlink short
      Task { [self] in
        await unlink(ids)
        await look()
      }
    }
  }

  public func onKeep() {
    guard takesTouches else { return }
    let ids = asked.map(\.id)
    guard !ids.isEmpty else { return }
    answered.formUnion(ids)
    Task { [self] in
      do {
        try await keep(ids)
      } catch {
        log.warning("The answer about a linked device was not kept: \(errorTypeName(error))")
      }
    }
  }
}
