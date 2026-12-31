import NyxDomain
import NyxFoundation
import os

// In-memory fakes of the repositories and ports the auth, onboarding, user, language,
// notification and push use cases take, and of an app lock cleanup. Each records its calls in
// `calls` and answers with its stubs in `Stubs`, which a test replaces through `stub(_:)`.

// MARK: - OnboardingRepository

/// An in-memory `OnboardingRepository` that holds nothing: every getter answers its stub, nil or
/// false unless stubbed.
public final class FakeOnboardingRepository: OnboardingRepository {
  public enum Call: Hashable, Sendable {
    case setPin(String)
    case getPin
    case setBiometricsEnabled(Bool)
    case isBiometricsEnabled
    case setDisplayName(String)
    case getDisplayName
    case setAvatar(String)
    case getAvatar
    case setUserInfo(displayName: String, avatar: String)
    case clearAll
    case clearData
  }

  public struct Stubs: Sendable {
    public var setPin: @Sendable (String) async throws -> Void = { _ in }
    public var getPin: @Sendable () async throws -> String? = { nil }
    public var setBiometricsEnabled: @Sendable (Bool) async throws -> Void = { _ in }
    public var isBiometricsEnabled: @Sendable () async throws -> Bool = { false }
    public var setDisplayName: @Sendable (String) async throws -> Void = { _ in }
    public var getDisplayName: @Sendable () async throws -> String? = { nil }
    public var setAvatar: @Sendable (String) async throws -> Void = { _ in }
    public var getAvatar: @Sendable () async throws -> String? = { nil }
    public var clearAll: @Sendable () async throws -> Void = {}

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func setPin(_ pin: String) async throws {
    try await state.record(.setPin(pin), \.setPin)(pin)
  }

  public func getPin() async throws -> String? {
    try await state.record(.getPin, \.getPin)()
  }

  public func setBiometricsEnabled(_ enabled: Bool) async throws {
    try await state.record(.setBiometricsEnabled(enabled), \.setBiometricsEnabled)(enabled)
  }

  public func isBiometricsEnabled() async throws -> Bool {
    try await state.record(.isBiometricsEnabled, \.isBiometricsEnabled)()
  }

  public func setDisplayName(_ displayName: String) async throws {
    try await state.record(.setDisplayName(displayName), \.setDisplayName)(displayName)
  }

  public func getDisplayName() async throws -> String? {
    try await state.record(.getDisplayName, \.getDisplayName)()
  }

  public func setAvatar(_ avatar: String) async throws {
    try await state.record(.setAvatar(avatar), \.setAvatar)(avatar)
  }

  public func getAvatar() async throws -> String? {
    try await state.record(.getAvatar, \.getAvatar)()
  }

  public func setUserInfo(displayName: String, avatar: String) async throws {
    state.record(.setUserInfo(displayName: displayName, avatar: avatar)) { _ in () }
  }

  public func clearAll() async throws {
    try await state.record(.clearAll, \.clearAll)()
  }

  public func clearData() async throws {
    state.record(.clearData) { _ in () }
  }
}

// MARK: - UserRepository

/// An in-memory `UserRepository` with no user unless stubbed.
public final class FakeUserRepository: UserRepository {
  public enum Call: Hashable, Sendable {
    case getCurrentUser
    case getLockScreenProfile
    case updateAvatar(String)
    case saveOnboardingProfile(displayName: String, avatar: String?, biometricsEnabled: Bool)
    case isSetupComplete
    case repairSetupFlag
    case clearUserData
  }

  public struct Stubs: Sendable {
    public var getCurrentUser: @Sendable () async throws -> User? = { nil }
    public var getLockScreenProfile: @Sendable () async throws -> LockScreenProfile? = { nil }
    public var saveOnboardingProfile:
      @Sendable (_ displayName: String, _ avatar: String?, _ biometricsEnabled: Bool) async throws
        ->
        Void = { _, _, _ in }
    public var isSetupComplete: @Sendable () async throws -> Bool = { false }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func getCurrentUser() async throws -> User? {
    try await state.record(.getCurrentUser, \.getCurrentUser)()
  }

  public func getLockScreenProfile() async throws -> LockScreenProfile? {
    try await state.record(.getLockScreenProfile, \.getLockScreenProfile)()
  }

  public func updateAvatar(_ avatarUrl: String) async throws {
    state.record(.updateAvatar(avatarUrl)) { _ in () }
  }

  public func saveOnboardingProfile(
    displayName: String, avatar: String?, biometricsEnabled: Bool
  ) async throws {
    let save = state.record(
      .saveOnboardingProfile(
        displayName: displayName, avatar: avatar, biometricsEnabled: biometricsEnabled),
      \.saveOnboardingProfile)
    try await save(displayName, avatar, biometricsEnabled)
  }

  public func isSetupComplete() async throws -> Bool {
    try await state.record(.isSetupComplete, \.isSetupComplete)()
  }

  public func repairSetupFlag() async throws {
    state.record(.repairSetupFlag) { _ in () }
  }

  public func clearUserData() async throws {
    state.record(.clearUserData) { _ in () }
  }
}

// MARK: - LanguageRepository

/// An in-memory `LanguageRepository` that offers no language unless stubbed, with English
/// selected.
public final class FakeLanguageRepository: LanguageRepository {
  public enum Call: Hashable, Sendable {
    case getAvailableLanguages
    case getCurrentLanguage
    case setCurrentLanguage(languageCode: String)
  }

  public struct Stubs: Sendable {
    public var getAvailableLanguages: @Sendable () async throws -> [Language] = { [] }
    public var getCurrentLanguage: @Sendable () async throws -> Language = {
      Language(code: "en", displayName: "English", isSelected: true)
    }
    public var setCurrentLanguage: @Sendable (_ languageCode: String) async throws -> Void = {
      _ in
    }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func getAvailableLanguages() async throws -> [Language] {
    try await state.record(.getAvailableLanguages, \.getAvailableLanguages)()
  }

  public func getCurrentLanguage() async throws -> Language {
    try await state.record(.getCurrentLanguage, \.getCurrentLanguage)()
  }

  public func setCurrentLanguage(languageCode: String) async throws {
    let set = state.record(.setCurrentLanguage(languageCode: languageCode), \.setCurrentLanguage)
    try await set(languageCode)
  }
}

// MARK: - DatabaseLock

/// A `DatabaseLock` that opens and closes at once unless stubbed, and counts both.
public final class RecordingDatabaseLock: DatabaseLock {
  public enum Call: Hashable, Sendable {
    case openForSession
    case closeForLock
  }

  public struct Stubs: Sendable {
    public var openForSession: @Sendable () async throws -> Void = {}
    public var closeForLock: @Sendable () async -> Void = {}

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())
  private let required = OSAllocatedUnfairLock<[Bool]>(initialState: [])

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  /// The `mustExist` of each open, oldest first.
  public var mustExist: [Bool] { required.withLock { $0 } }

  public func openForSession(mustExist: Bool) async throws {
    required.withLock { $0.append(mustExist) }
    try await state.record(.openForSession, \.openForSession)()
  }

  public func closeForLock() async {
    await state.record(.closeForLock, \.closeForLock)()
  }
}

// MARK: - BiometricVault

/// A `BiometricVault` that has a block and unlocks unless stubbed. `prepareUnlock` answers
/// `.ready` with a grant of its own.
public final class FakeBiometricVault: BiometricVault {
  public enum Call: Hashable, Sendable {
    case hasBlock
    case prepareUnlock(reason: String, cancelTitle: String)
    case isPrompting
    case unlock
    case enrol
    case removeBlock
  }

  public struct Grant: BiometricUnlockGrant {
    public init() {}
  }

  public struct Stubs: Sendable {
    public var hasBlock: @Sendable () async -> Bool = { true }
    public var prepareUnlock: @Sendable () async -> BiometricUnlockPreparation = {
      .ready(Grant())
    }
    public var isPrompting: @Sendable () async -> Bool = { false }
    public var unlock: @Sendable () async -> BiometricUnlockResult = { .success }
    public var enrol: @Sendable () async throws -> Void = {}
    public var removeBlock: @Sendable () async throws -> Void = {}

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func hasBlock() async -> Bool {
    await state.record(.hasBlock, \.hasBlock)()
  }

  public func prepareUnlock(reason: String, cancelTitle: String) async
    -> BiometricUnlockPreparation
  {
    await state.record(.prepareUnlock(reason: reason, cancelTitle: cancelTitle), \.prepareUnlock)()
  }

  public func isPrompting() async -> Bool {
    await state.record(.isPrompting, \.isPrompting)()
  }

  public func unlock(_ grant: any BiometricUnlockGrant) async -> BiometricUnlockResult {
    await state.record(.unlock, \.unlock)()
  }

  public func enrol() async throws {
    try await state.record(.enrol, \.enrol)()
  }

  public func removeBlock() async throws {
    try await state.record(.removeBlock, \.removeBlock)()
  }
}

// MARK: - PinProtector

/// A `PinProtector` whose calls succeed unless stubbed.
public final class FakePinProtector: PinProtector {
  public enum Call: Hashable, Sendable {
    case protect
    case commit
    case hasVault
    case hasCommittedVault
  }

  public struct Stubs: Sendable {
    public var protect: @Sendable () async throws -> String = { "v3:vault" }
    public var commit: @Sendable () async throws -> Void = {}
    public var hasVault: @Sendable () async -> Bool = { false }
    public var hasCommittedVault: @Sendable () async throws -> Bool = { false }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func protect(pin: String) async throws -> String {
    try await state.record(.protect, \.protect)()
  }

  public func commit() async throws {
    try await state.record(.commit, \.commit)()
  }

  public func hasVault() async -> Bool {
    await state.record(.hasVault, \.hasVault)()
  }

  public func hasCommittedVault() async throws -> Bool {
    try await state.record(.hasCommittedVault, \.hasCommittedVault)()
  }
}

// MARK: - PushRegistrationRepository

/// A `PushRegistrationRepository` whose calls do nothing unless stubbed.
public final class FakePushRegistrationRepository: PushRegistrationRepository {
  public enum Call: Hashable, Sendable {
    case syncOnConnection
    case pushAllowanceChanged(Bool)
    case removeRegistration
    case withdrawRingDismiss
  }

  public struct Stubs: Sendable {
    public var syncOnConnection: @Sendable () async throws -> Void = {}
    public var pushAllowanceChanged: @Sendable (Bool) async throws -> Void = { _ in }
    public var removeRegistration: @Sendable () async -> Void = {}
    public var withdrawRingDismiss: @Sendable () async -> Void = {}

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())
  private let readers = OSAllocatedUnfairLock(
    initialState: (next: 0, streams: [Int: AsyncStream<Void>.Continuation]()))

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func syncOnConnection() async throws {
    try await state.record(.syncOnConnection, \.syncOnConnection)()
  }

  public func pushAllowanceChanged(to allowed: Bool) async throws {
    try await state.record(.pushAllowanceChanged(allowed), \.pushAllowanceChanged)(allowed)
  }

  public func withdrawRingDismiss() async {
    await state.record(.withdrawRingDismiss, \.withdrawRingDismiss)()
  }

  /// A stream registered from this access on, which sees every later `signalResumed()`; signals it
  /// has not taken yet are merged into one.
  public var resumed: AsyncStream<Void> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let id = readers.withLock { readers in
      defer { readers.next += 1 }
      readers.streams[readers.next] = continuation
      return readers.next
    }
    continuation.onTermination = { [weak self] _ in
      _ = self?.readers.withLock { $0.streams.removeValue(forKey: id) }
    }
    return stream
  }

  /// How many streams of `resumed` are registered and not ended.
  public var resumedReaderCount: Int { readers.withLock { $0.streams.count } }

  /// One resumption, for every registered stream of `resumed`.
  public func signalResumed() {
    for reader in readers.withLock({ Array($0.streams.values) }) { reader.yield() }
  }

  /// Ends every registered stream of `resumed`, as a repository that stops would.
  public func endCues() {
    for reader in readers.withLock({ Array($0.streams.values) }) { reader.finish() }
  }

  public func removeRegistration() async {
    await state.record(.removeRegistration, \.removeRegistration)()
  }
}

// MARK: - NotificationAccessRepository

/// A `NotificationAccessRepository` that remembers the request it records: `requested` turns true
/// at `markPermissionRequested()` and is what `wasPermissionRequested()` answers, unless that is
/// stubbed. The permission needs a request until `requestNeeded` is set false.
public final class FakeNotificationAccessRepository: NotificationAccessRepository {
  public enum Call: Hashable, Sendable {
    case isPermissionRequestNeeded
    case wasPermissionRequested
    case markPermissionRequested
    case getAccess
  }

  public struct Stubs: Sendable {
    /// Answers `wasPermissionRequested()` in place of `requested` when set: a read that blocks or
    /// fails.
    public var wasPermissionRequested: (@Sendable () async throws -> Bool)?

    public init() {}
  }

  private struct Access: Sendable {
    var requestNeeded = true
    var requested = false
    var access = NotificationAccess(notificationsEnabled: true, fullScreenIntentBlocked: false)
  }

  private let state = FakeState<Call, Stubs>(Stubs())
  private let access = OSAllocatedUnfairLock(initialState: Access())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  /// What `isPermissionRequestNeeded()` answers.
  public var requestNeeded: Bool {
    get { access.withLock { $0.requestNeeded } }
    set { access.withLock { $0.requestNeeded = newValue } }
  }

  /// Whether the request was recorded.
  public var requested: Bool {
    get { access.withLock { $0.requested } }
    set { access.withLock { $0.requested = newValue } }
  }

  public func isPermissionRequestNeeded() async throws -> Bool {
    state.record(.isPermissionRequestNeeded) { _ in () }
    return requestNeeded
  }

  public func wasPermissionRequested() async throws -> Bool {
    if let stub = state.record(.wasPermissionRequested, \.wasPermissionRequested) {
      return try await stub()
    }
    return requested
  }

  public func markPermissionRequested() async throws {
    state.record(.markPermissionRequested) { _ in () }
    requested = true
  }

  /// What `getAccess()` answers: notifications allowed, and no full-screen intent permission to
  /// miss, as iOS has none, unless set.
  public var notificationAccess: NotificationAccess {
    get { access.withLock { $0.access } }
    set { access.withLock { $0.access = newValue } }
  }

  public func getAccess() async throws -> NotificationAccess {
    state.record(.getAccess) { _ in () }
    return notificationAccess
  }
}

// MARK: - Push allowance

/// What a test says the privacy level allows: push, unless `allowed` is set to false.
public final class FakePushAllowance: Sendable {
  private let value = OSAllocatedUnfairLock(initialState: true)

  public init() {}

  public var allowed: Bool {
    get { value.withLock { $0 } }
    set { value.withLock { $0 = newValue } }
  }

  public var read: @Sendable () -> Bool { { [value] in value.withLock { $0 } } }
}

// MARK: - NotificationPermissionPrompter

/// A `NotificationPermissionPrompter` that counts the dialogs it was asked to raise, and grants
/// what the test answers in the dialog (`onResult(_:)`), as Android's
/// `NotificationPermissionRequester` does. `grants` is hot, as the port's is: each access
/// registers a stream that sees the grants made from then on.
public final class RecordingNotificationPermissionPrompter: NotificationPermissionPrompter {
  private struct State: Sendable {
    var requests = 0
    var onRequest: @Sendable () -> Void = {}
    var nextReader = 0
    var readers: [Int: AsyncStream<Void>.Continuation] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// How many times the dialog was asked for.
  public var requests: Int { state.withLock { $0.requests } }

  /// Runs `action` at each request, before it is counted.
  public func onRequest(_ action: @escaping @Sendable () -> Void) {
    state.withLock { $0.onRequest = action }
  }

  /// The user's answer in the dialog: an allow is one grant for every registered stream of
  /// `grants`, and a deny is none.
  public func onResult(_ granted: Bool) {
    guard granted else { return }
    let readers = state.withLock { Array($0.readers.values) }
    for reader in readers { reader.yield() }
  }

  public var grants: AsyncStream<Void> {
    let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
    let id = state.withLock { state in
      defer { state.nextReader += 1 }
      state.readers[state.nextReader] = continuation
      return state.nextReader
    }
    continuation.onTermination = { [weak self] _ in
      _ = self?.state.withLock { $0.readers.removeValue(forKey: id) }
    }
    return stream
  }

  public func requestNotificationPermission() {
    state.withLock { $0.onRequest }()
    state.withLock { $0.requests += 1 }
  }
}

// MARK: - IncomingNotificationsClearer

/// An `IncomingNotificationsClearer` that records what it was asked to clear.
public final class RecordingIncomingNotificationsClearer: IncomingNotificationsClearer {
  private struct State: Sendable {
    var cleared: [Set<NotificationKind>] = []
    var alertsForgotten = 0
    var onClear: @Sendable (Set<NotificationKind>) -> Void = { _ in }
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// The kinds of each `clearIncoming(_:)`, in order.
  public var cleared: [Set<NotificationKind>] { state.withLock { $0.cleared } }

  /// How many times `forgetAlerts()` ran.
  public var alertsForgotten: Int { state.withLock { $0.alertsForgotten } }

  /// Runs `action` at each `clearIncoming(_:)`, after it is recorded.
  public func onClear(_ action: @escaping @Sendable (Set<NotificationKind>) -> Void) {
    state.withLock { $0.onClear = action }
  }

  public func clearIncoming(_ kinds: Set<NotificationKind>) {
    let action = state.withLock { state in
      state.cleared.append(kinds)
      return state.onClear
    }
    action(kinds)
  }

  public func forgetAlerts() {
    state.withLock { $0.alertsForgotten += 1 }
  }
}

// MARK: - AppLockCleanup

/// An `AppLockCleanup` that records each of its two parts and runs its stubs.
public final class RecordingAppLockCleanup: AppLockCleanup {
  public enum Call: Hashable, Sendable {
    case onLocked
    case finishAfterLock
  }

  public struct Stubs: Sendable {
    public var onLocked: @Sendable () throws -> Void = {}
    public var finishAfterLock: @Sendable () async throws -> Void = {}

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  @MainActor
  public func onLocked() throws {
    try state.record(.onLocked, \.onLocked)()
  }

  public func finishAfterLock() async throws {
    try await state.record(.finishAfterLock, \.finishAfterLock)()
  }
}

/// A `JoinMarker` in memory, which outlives what a test calls a process. `failsToRead` stands for
/// a store the lock has closed.
public final class MemoryJoinMarker: JoinMarker {
  private struct State {
    var stage: JoinStage?
    var failsToRead = false
  }

  private let state: OSAllocatedUnfairLock<State>

  public init(_ stage: JoinStage? = nil) {
    state = OSAllocatedUnfairLock(initialState: State(stage: stage))
  }

  public var current: JoinStage? { state.withLock { $0.stage } }

  public func failsToRead(_ fails: Bool) { state.withLock { $0.failsToRead = fails } }

  public func stage() throws -> JoinStage? {
    try state.withLock {
      if $0.failsToRead { throw TestFailure("locked") }
      return $0.stage
    }
  }

  public func mark(_ stage: JoinStage) throws { state.withLock { $0.stage = stage } }

  public func clear() throws { state.withLock { $0.stage = nil } }

  public func finish() throws { try clear() }
}

/// A `HistoryArrival` in memory, which outlives what a test calls a process. `failsToRead` stands
/// for a store the lock has closed.
public final class MemoryHistoryArrival: HistoryArrival {
  private struct State {
    var arrived = false
    var ask: HistoryAsk?
    var failsToRead = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  public func failsToRead(_ fails: Bool) { state.withLock { $0.failsToRead = fails } }

  public func hasArrived() throws -> Bool {
    try state.withLock {
      if $0.failsToRead { throw TestFailure("locked") }
      return $0.arrived
    }
  }

  public func markArrived() throws { state.withLock { $0.arrived = true } }

  public func ask() throws -> HistoryAsk? {
    try state.withLock {
      if $0.failsToRead { throw TestFailure("locked") }
      return $0.ask
    }
  }

  public func setAsk(_ ask: HistoryAsk?) throws { state.withLock { $0.ask = ask } }
}

/// What a screen sees of the history owed to a linked device, moved by hand.
public final class FakeHistoryWatching: HistoryWatching {
  private struct State {
    var awaited: [Bool] = []
    var tries = 0
  }

  private let value = StateCell<HistoryState?>(nil)
  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// Each value `setAwaited` was given.
  public var awaited: [Bool] { state.withLock { $0.awaited } }
  public var tries: Int { state.withLock { $0.tries } }

  public func set(_ history: HistoryState?) { value.value = history }

  public var historyState: HistoryState? { value.value }

  public func observeHistoryState() -> AsyncStream<HistoryState?> { value.observe() }

  public func setAwaited(_ awaited: Bool) { state.withLock { $0.awaited.append(awaited) } }

  public func tryNow() { state.withLock { $0.tries += 1 } }
}
