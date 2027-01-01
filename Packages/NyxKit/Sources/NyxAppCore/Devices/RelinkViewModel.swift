import NyxDesignSystem
import NyxDomain
import NyxFoundation
import Observation

/// An account that is at maximum already and has a device linked below it: the person is asked once
/// to unlink it. nyx-android's `RelinkViewModel`. A yes asks for the PIN, as Remove does; "Not now"
/// keeps the device, which is not asked about again.
@MainActor
@Observable
public final class RelinkViewModel {
  /// The devices the sheet names; empty while there is nothing to ask, before the PIN and while the
  /// level changes.
  public var asked: [RelinkDevice] {
    isOpen && !switching ? found.filter { !answered.contains($0.id) } : []
  }

  /// The PIN prompt in front of the unlink.
  @ObservationIgnored public let stepUp: PinStepUpPrompt

  private var found: [RelinkDevice] = []
  private var answered: Set<String> = []
  private var isOpen = false
  private var switching = false

  @ObservationIgnored private let sessionOpen: @Sendable () -> AsyncStream<Bool>
  @ObservationIgnored private let levels: @Sendable () -> AsyncStream<PrivacyLevel>
  @ObservationIgnored private let changing: @Sendable () -> AsyncStream<Bool>
  @ObservationIgnored private let unasked: @Sendable () async throws -> [RelinkDevice]
  @ObservationIgnored private let keep: @Sendable ([String]) async throws -> Void
  @ObservationIgnored private let unlink: @Sendable ([String]) async -> Void
  @ObservationIgnored private let log = NyxLog(.settings)

  /// `unasked` and `keep` are asked only while the session is open: they read its database.
  public init(
    sessionOpen: @escaping @Sendable () -> AsyncStream<Bool>,
    levels: @escaping @Sendable () -> AsyncStream<PrivacyLevel>,
    changing: @escaping @Sendable () -> AsyncStream<Bool>,
    unasked: @escaping @Sendable () async throws -> [RelinkDevice],
    keep: @escaping @Sendable ([String]) async throws -> Void,
    unlink: @escaping @Sendable ([String]) async -> Void,
    pinStepUp: PinStepUp
  ) {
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

  public func onUnlink() {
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
