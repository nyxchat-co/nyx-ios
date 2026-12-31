import NyxFoundation
import os

/// Where Tor stands, now and on every change.
public struct ObserveTorStateUseCase: Sendable {
  private let repository: any TorRepository

  public init(repository: any TorRepository) {
    self.repository = repository
  }

  public func callAsFunction() -> AsyncStream<TorState> { repository.state() }
}

/// The saved bridge choice.
public struct GetTorBridgesUseCase: Sendable {
  private let repository: any TorRepository

  public init(repository: any TorRepository) {
    self.repository = repository
  }

  public func callAsFunction() throws -> TorBridgeConfig { try repository.bridges() }
}

/// Saves a bridge choice and hands it to the running Tor, which keeps its route when the choice
/// allows it: nyx-android's `ApplyTorBridgesUseCase`.
public struct ApplyTorBridgesUseCase: Sendable {
  private let repository: any TorRepository

  public init(repository: any TorRepository) {
    self.repository = repository
  }

  /// - Throws: `InvalidTorBridgesError` when `config` is refused; nothing is saved then.
  public func callAsFunction(_ config: TorBridgeConfig) async throws {
    try await repository.applyBridges(config)
  }
}

/// The route of the Tor client, now and on every change.
public struct ObserveTorRouteUseCase: Sendable {
  private let repository: any TorRepository

  public init(repository: any TorRepository) {
    self.repository = repository
  }

  public func callAsFunction() -> AsyncStream<TorRouteState> { repository.route() }
}

/// Starts Tor with the saved bridges.
public struct StartTorUseCase: Sendable {
  private let repository: any TorRepository

  public init(repository: any TorRepository) {
    self.repository = repository
  }

  public func callAsFunction() async throws { try await repository.start() }
}

/// The Tor screen is left: Tor stops unless a whistle or the organisations' list still needs it.
public struct ReleaseTorUseCase: Sendable {
  private let repository: any TorRepository

  public init(repository: any TorRepository) {
    self.repository = repository
  }

  public func callAsFunction() async { await repository.release() }
}

/// Stops Tor and deletes its saved state on this phone.
public struct ResetTorUseCase: Sendable {
  private let repository: any TorRepository

  public init(repository: any TorRepository) {
    self.repository = repository
  }

  public func callAsFunction() async { await repository.reset() }
}

/// Whether this build can offer "Use Tor for all chats" at all: nyx-android's
/// `IsTorForAllAvailableUseCase`.
public struct IsTorForAllAvailableUseCase: Sendable {
  private let repository: any MediatorRouteRepository

  public init(repository: any MediatorRouteRepository) {
    self.repository = repository
  }

  public func callAsFunction() -> Bool { repository.isAvailable }
}

/// The privacy level, the current value first and then each change.
public struct ObservePrivacyLevelUseCase: Sendable {
  private let repository: any MediatorRouteRepository

  public init(repository: any MediatorRouteRepository) {
    self.repository = repository
  }

  public func callAsFunction() -> AsyncStream<PrivacyLevel> { repository.observePrivacyLevel() }
}

/// How a change of the `PrivacyLevel` ended.
public enum PrivacyLevelResult: Sendable, Hashable {
  /// The level is in force and stored.
  case applied
  /// The level is in force for this run of the app, but could not be stored: a restart would not
  /// keep it.
  case notSaved
  /// A change that could not be made: the level stays as it was (the calls could not be withdrawn,
  /// or a lowering could not be stored).
  case notChanged
  /// What the level carries along could not be done, so the level was put back as it was.
  case failed
}

/// Moves to a `PrivacyLevel` and runs what the level carries: the route (Tor on or off), and the
/// push registration, which the maximum level withdraws and the others register again. The route
/// moves first, so the unregister of a push that goes off leaves over Tor; leaving the maximum level stores the level first.
///
/// A level is never left half applied: when the push cannot be moved, the level goes back to the one
/// before (`PrivacyLevelResult.failed`).
///
/// One change runs at a time, whoever asks: the app holds a single instance, and every change holds
/// a lock from reading the level it leaves to the last thing it carries along. `switching` is on
/// while one runs or waits.
public final class SetPrivacyLevelUseCase: Sendable {
  private let routes: any MediatorRouteRepository
  private let push: any PushRegistrationRepository
  private let lock = AsyncLock()
  private let busy = OSAllocatedUnfairLock(
    initialState: (count: 0, observers: [Int: AsyncStream<Bool>.Continuation](), next: 0))

  private let syncRecorder = OSAllocatedUnfairLock<(any SyncRecording)?>(initialState: nil)
  private let floor = OSAllocatedUnfairLock<(@Sendable () async -> PrivacyLevel?)?>(
    initialState: nil)

  public init(routes: any MediatorRouteRepository, push: any PushRegistrationRepository) {
    self.routes = routes
    self.push = push
  }

  /// The lowest level a person may choose here, which a linked device has: the account's own. Nil
  /// from `provider` (the main device, or an account of one device) sets none.
  public func setFloor(_ provider: @escaping @Sendable () async -> PrivacyLevel?) {
    floor.withLock { $0 = provider }
  }

  /// Tells the other devices of the account about a level the person chose here
  /// (`SyncRecording`).
  public func setSyncRecorder(_ recorder: any SyncRecording) {
    syncRecorder.withLock { $0 = recorder }
  }

  /// Whether a change of the level runs or waits for one that runs, the current value first and
  /// then each change.
  public func switching() -> AsyncStream<Bool> {
    let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
    let id = busy.withLock { state in
      defer { state.next += 1 }
      state.observers[state.next] = continuation
      continuation.yield(state.count > 0)
      return state.next
    }
    continuation.onTermination = { [busy] _ in
      busy.withLock { _ = $0.observers.removeValue(forKey: id) }
    }
    return stream
  }

  /// A change the person asked for.
  public func callAsFunction(_ target: PrivacyLevel) async -> PrivacyLevelResult {
    await inTurn(target, ifAt: nil, leaving: nil) ?? .notChanged
  }

  /// A change tapped while the level was `expected`: nil, with nothing done, when it is another one
  /// by the time the change's turn comes. `leaving` is for the offer of Standard alone
  /// (`MediatorRouteRepository.setPrivacyLevel(_:leaving:)`).
  public func callAsFunction(
    _ target: PrivacyLevel, ifAt expected: PrivacyLevel, leaving: PrivacyLevel? = nil
  ) async -> PrivacyLevelResult? {
    await inTurn(target, ifAt: expected, leaving: leaving)
  }

  /// A raise made past the change above: a restore takes its file's level, and never puts it back,
  /// which a change does when the push cannot follow. The ring dismiss is taken back first, as for
  /// any raise; `raise` writes the level, cancelled or not.
  public func raising(_ raise: () -> Void) async {
    let locked = (try? await lock.lock()) != nil
    defer { if locked { lock.unlock() } }
    routes.setRaisePending(true)
    defer { routes.setRaisePending(false) }
    await push.withdrawRingDismiss()
    raise()
  }

  /// One change at a time. Nil only when the level is not `expected`.
  private func inTurn(
    _ target: PrivacyLevel, ifAt expected: PrivacyLevel?, leaving: PrivacyLevel?
  ) async -> PrivacyLevelResult? {
    count(+1)
    defer { count(-1) }
    // A cancelled wait changes nothing
    guard (try? await lock.lock()) != nil else { return .notChanged }
    defer { lock.unlock() }
    if let lowest = await floor.withLock({ $0 })?(), target < lowest { return .notChanged }
    let from = routes.privacyLevel
    if let expected, from != expected { return nil }
    let result = await change(to: target, leaving: leaving)
    if from != target, result == .applied || result == .notSaved {
      await syncRecorder.withLock { $0 }?.settingsChanged(name: nil, level: target.backupName)
    }
    return result
  }

  private func count(_ delta: Int) {
    busy.withLock { state in
      let before = state.count > 0
      state.count += delta
      let after = state.count > 0
      if before != after { for observer in state.observers.values { observer.yield(after) } }
    }
  }

  private func change(to target: PrivacyLevel, leaving: PrivacyLevel?) async
    -> PrivacyLevelResult
  {
    let from = routes.privacyLevel
    if from == target { return .applied }
    // Before a raise moves the level, the mediator is told to take no dismiss from here any more,
    // and nothing of this phone posts one from now on
    let isRaise = target > from
    if isRaise { routes.setRaisePending(true) }
    defer { if isRaise { routes.setRaisePending(false) } }
    if isRaise { await push.withdrawRingDismiss() }
    let stored = await routes.setPrivacyLevel(target, leaving: leaving)
    // An unstored raise holds for this run of the app; any other unstored change left the level as
    // it was
    if !stored, routes.privacyLevel != target { return .notChanged }
    if await carryAlong(from: from, to: target) { return stored ? .applied : .notSaved }
    _ = await routes.setPrivacyLevel(from)
    return .failed
  }

  private func carryAlong(from: PrivacyLevel, to target: PrivacyLevel) async -> Bool {
    guard target.pushAllowed != from.pushAllowed else { return true }
    do {
      try await push.pushAllowanceChanged(to: target.pushAllowed)
      return true
    } catch {
      return false
    }
  }
}

/// The first choice of a privacy level, which onboarding asks for before anything goes to the
/// network. Until then the account reads as `.maximum`, with no push registered.
public struct ChooseInitialPrivacyLevelUseCase: Sendable {
  private let routes: any MediatorRouteRepository
  private let push: any PushRegistrationRepository

  public init(routes: any MediatorRouteRepository, push: any PushRegistrationRepository) {
    self.routes = routes
    self.push = push
  }

  /// Whether the build offers the levels above standard.
  public var offersTor: Bool { routes.isAvailable }

  /// - Returns: whether the choice is stored; nothing changes when it is not.
  public func callAsFunction(_ level: PrivacyLevel) async -> Bool {
    guard routes.chooseInitialLevel(level) else { return false }
    // The registrar also reads the level when it syncs, so a push that cannot be asked now is
    // registered then
    if level.pushAllowed { try? await push.pushAllowanceChanged(to: true) }
    return true
  }

  /// Setup is about to complete with no choice made, which only a restore of an archive with no
  /// level can do: the account takes Maximum.
  public func ensureChosen() -> Bool {
    routes.isLevelChosen || routes.chooseInitialLevel(.maximum)
  }
}

/// Setup could not complete because no privacy level could be stored.
public struct PrivacyLevelNotStoredError: Error, Sendable, Equatable {
  public init() {}
}
