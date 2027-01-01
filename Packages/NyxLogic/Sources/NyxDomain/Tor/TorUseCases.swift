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
  /// A linked device asked to go below its main device's level, or does not know that level:
  /// nothing was changed.
  case belowMain
}

/// Which device of the account a change of the level is made on.
public enum AccountLevelRole: Sendable, Hashable {
  /// The main device, or an account of one device: the level goes wherever the person says.
  case main
  /// A linked device goes no lower than its main device, as far as that one's level is known.
  case linked(mainLevel: PrivacyLevel?)

  func refuses(lowering target: PrivacyLevel) -> Bool {
    guard case .linked(let known) = self else { return false }
    return known.map { target < $0 } ?? true
  }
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
///
/// A linked device goes no lower than its main device (`AccountLevelRole`). Its raise is sent to
/// the main device, its lowering to nobody.
///
/// A move to Maximum that comes with the person's yes also unlinks the devices that were linked
/// below it (`RelinkOnRaise`): the yes is noted before the change, the devices go only once the level
/// is in force, and a change that failed unlinks nothing.
public final class SetPrivacyLevelUseCase: Sendable {
  private let routes: any MediatorRouteRepository
  private let push: any PushRegistrationRepository
  private let lock = AsyncLock()
  private let busy = OSAllocatedUnfairLock(
    initialState: (count: 0, observers: [Int: AsyncStream<Bool>.Continuation](), next: 0))

  private let syncRecorder = OSAllocatedUnfairLock<(any SyncRecording)?>(initialState: nil)
  private let role = OSAllocatedUnfairLock<@Sendable () async throws -> AccountLevelRole>(
    initialState: { .main })
  private let relink = OSAllocatedUnfairLock<(@Sendable () -> any RelinkOnRaise)?>(
    initialState: nil)

  public init(routes: any MediatorRouteRepository, push: any PushRegistrationRepository) {
    self.routes = routes
    self.push = push
  }

  /// Which device this is, asked at each change that needs it. A role that cannot be read
  /// lowers nothing.
  public func setRole(_ provider: @escaping @Sendable () async throws -> AccountLevelRole) {
    role.withLock { $0 = provider }
  }

  /// What unlinks the devices linked below Maximum, asked at each change that needs it.
  public func setRelink(_ provider: @escaping @Sendable () -> any RelinkOnRaise) {
    relink.withLock { $0 = provider }
  }

  /// The person's yes, given once Maximum is in force, to unlinking `ids`.
  public func unlinkAtMaximum(_ ids: [String]) async {
    _ = await serialized {
      do {
        try await relink.withLock { $0 }?().owe(ids)
      } catch {
        return
      }
      await finishUnlink()
    }
  }

  /// Finishes an unlink that an earlier run left noted.
  public func finishRelink() async {
    _ = await serialized { await finishUnlink() }
  }

  /// What could not be unlinked stays noted for the next time, and the change of the level it came
  /// with stands. The level is changed already, so a caller that is cancelled still finishes.
  private func finishUnlink() async {
    guard let provider = relink.withLock({ $0 }) else { return }
    await Task { try? await provider().finish() }.value
  }

  /// Whether this is a linked device for which `target` is lower than both its level and what it
  /// may go down to.
  ///
  /// - Throws: what reading the account throws.
  public func isBelowMain(_ target: PrivacyLevel) async throws -> Bool {
    guard target < routes.privacyLevel else { return false }
    return try await currentRole().refuses(lowering: target)
  }

  private func currentRole() async throws -> AccountLevelRole {
    try await role.withLock { $0 }()
  }

  /// A raise another device of the account made, taken over here: it is not told back, and a
  /// lower level changes nothing. `.applied` only when the level in force is known and stored.
  public func takeOver(_ target: PrivacyLevel) async -> PrivacyLevelResult {
    await serialized {
      if target > routes.privacyLevel { return await change(to: target, leaving: nil) }
      // In force already, but perhaps only as the guess, or by a raise that could not be written
      return routes.isLevelKnown && routes.storeRaise() ? .applied : .notSaved
    } ?? .notChanged
  }

  /// Queues the level in force for the account's other devices, with no change under way. A level
  /// that could not be read is not one the account chose, and is told to nobody.
  public func tellInForce() async {
    _ = await serialized {
      guard routes.isLevelKnown else { return }
      let recorder = syncRecorder.withLock { $0 }
      let level = routes.privacyLevel.backupName
      await Task { await recorder?.tellLevel(level) }.value
    }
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

  /// `switching` as it stands now.
  public var isSwitching: Bool { busy.withLock { $0.count > 0 } }

  /// A change the person asked for. `unlinking` are the devices they agreed to unlink with a move
  /// to Maximum.
  public func callAsFunction(_ target: PrivacyLevel, unlinking ids: [String] = []) async
    -> PrivacyLevelResult
  {
    await inTurn(target, ifAt: nil, leaving: nil, unlinking: ids) ?? .notChanged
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
  /// which a change does when the push cannot follow. It is announced as any raise is; `raise`
  /// writes the level, cancelled or not.
  public func raising(_ raise: () -> Void) async {
    let locked = (try? await lock.lock()) != nil
    defer { if locked { lock.unlock() } }
    routes.setRaisePending(true)
    defer { routes.setRaisePending(false) }
    raise()
  }

  /// One change the person asked for. Nil only when the level is not `expected`.
  private func inTurn(
    _ target: PrivacyLevel, ifAt expected: PrivacyLevel?, leaving: PrivacyLevel?,
    unlinking ids: [String] = []
  ) async -> PrivacyLevelResult? {
    let done: PrivacyLevelResult?? = await serialized {
      await changeByThePerson(to: target, ifAt: expected, leaving: leaving, unlinking: ids)
    }
    return done ?? .notChanged
  }

  private func changeByThePerson(
    to target: PrivacyLevel, ifAt expected: PrivacyLevel?, leaving: PrivacyLevel?,
    unlinking ids: [String]
  ) async -> PrivacyLevelResult? {
    let from = routes.privacyLevel
    if let expected, from != expected { return nil }
    var isLinked = false
    if target < from {
      guard let role = try? await currentRole() else { return .notChanged }
      if role.refuses(lowering: target) { return .belowMain }
      isLinked = role != .main
    }
    // The person's pick is the later word than a raise still owed to a linked device. Let go before
    // the change: a process that ends while it is carried along must not take the raise next time
    if from != target, !isLinked { await letKeptRaiseGo() }
    // Noted before the change: a process that ends between the two leaves the unlink to the next
    // session
    if target.maxAnonymity, !ids.isEmpty {
      do {
        try await relink.withLock { $0 }?().owe(ids)
      } catch {
        return .failed
      }
    }
    let result = await change(to: target, leaving: leaving)
    await finishUnlink()
    // A linked device's lowering is its own matter: the main device takes raises only
    if from != target, !isLinked, result == .applied || result == .notSaved { await tell(target) }
    return result
  }

  private func letKeptRaiseGo() async {
    let recorder = syncRecorder.withLock { $0 }
    await Task { await recorder?.levelPicked() }.value
  }

  /// The level is changed already, so a caller that is cancelled still tells it.
  private func tell(_ level: PrivacyLevel) async {
    let recorder = syncRecorder.withLock { $0 }
    await Task { await recorder?.settingsChanged(name: nil, level: level.backupName) }.value
  }

  /// One change at a time. Nil when the wait for the turn was cancelled: nothing was done.
  private func serialized<Value: Sendable>(_ body: () async -> Value) async -> Value? {
    count(+1)
    defer { count(-1) }
    guard (try? await lock.lock()) != nil else { return nil }
    defer { lock.unlock() }
    return await body()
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
    // A raise is announced before the level moves
    let isRaise = target > from
    if isRaise { routes.setRaisePending(true) }
    defer { if isRaise { routes.setRaisePending(false) } }
    let stored = await routes.setPrivacyLevel(target, leaving: leaving)
    // An unstored raise holds for this run of the app; any other unstored change left the level as
    // it was
    if !stored, routes.privacyLevel != target { return .notChanged }
    if await carryAlong(from: from, to: target) { return stored ? .applied : .notSaved }
    // The way back from a lowering is a raise too
    if from > target { routes.setRaisePending(true) }
    _ = await routes.setPrivacyLevel(from)
    if from > target { routes.setRaisePending(false) }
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
