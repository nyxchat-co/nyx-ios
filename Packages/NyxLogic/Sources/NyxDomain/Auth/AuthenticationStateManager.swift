import NyxFoundation
import os

/// Manages the app-wide authentication state and coordinates the Navia initialisation.
///
/// It is responsible for:
/// - tracking when the user has completed setup;
/// - tracking when the user has a valid session;
/// - starting the Navia initialisation when both hold;
/// - cleaning up Navia at logout, after the mediator socket is down and the inbound message in its
///   handlers has finished;
/// - locking the session at the app-lock deadline and closing it right after
///   (`docs/protocols/push.md`, "What a woken app does"; see `onLocked()`);
/// - taking the push registration away at logout, while the mediator socket is still up;
/// - asking for the notification permission when Home shows, once per install;
/// - taking the account's message notifications out of Notification Center at logout, and not at
///   the lock;
/// - handing the attachment transfers the PIN, once Navia is open, for their stale sweep and what
///   is left unfinished, and stopping them at logout;
/// - opening the `KeyGate` at each PIN, whose unlock has loaded the data keys, and closing it
///   when the session closes, which wipes them;
/// - opening the encrypted database at each PIN, before the session turns authenticated, and
///   closing it below the stores when the session closes (`DatabaseLock`);
/// - parking the session before iOS suspends the app: the close of a lock, with the keys left in a
///   one-time `SessionTicket` that a return inside the lock deadline resumes from, with no PIN
///   (`park(closeAfter:)`, `resumeParked()`).
///
/// So Navia is only available to authenticated users.
///
/// `DisconnectWebSocketUseCase`, `RemovePushRegistrationUseCase`, the `AppLockCleanup` set and the
/// `AttachmentTransferRepository` come through closures, called at the first logout, lock or PIN
/// that needs them, as Android's `Provider`s are: each one reaches the socket or the database,
/// which the app does not build at process start. `RequestNotificationPermissionUseCase`,
/// `ClearIncomingNotificationsUseCase`, the `KeyGate` and the `DatabaseLock` are taken directly:
/// building them touches no file and no key.
///
/// Nothing here asks for a push token. The push registrar does, on a connection whose session
/// lists `push/1` (`docs/protocols/push.md`, "What a woken app does").
///
/// The PIN, setup and logout entry points run on the main actor, as Android's run on
/// `Dispatchers.Main`, and so do the Navia initialise, the notification permission request and the
/// lock's teardown they start. `onLocked()` and the state reads are safe from any thread.
///
/// Android's `EngagedCallHook`, which holds the close of a lock back while a call is engaged, is
/// not here: the app has no calls yet, so the close follows the lock at once.
public final class AuthenticationStateManager: Sendable {
  private let naviaInitializer: NaviaInitializer
  private let disconnectWebSocketUseCase: @Sendable () -> DisconnectWebSocketUseCase
  private let removePushRegistration: @Sendable () -> RemovePushRegistrationUseCase
  private let requestNotificationPermission: RequestNotificationPermissionUseCase
  private let clearIncomingNotifications: ClearIncomingNotificationsUseCase
  private let appLockCleanups: @Sendable () throws -> [any AppLockCleanup]
  private let attachmentTransfers: @Sendable () -> any AttachmentTransferRepository
  private let keyGate: KeyGate
  private let databaseLock: any DatabaseLock
  /// Read by the wiring test, which checks that the container hands over the app's ticket.
  let ticket: any SessionTicket
  /// Ends a running device transfer and backup write: a logout erases what they work on.
  private let stopDeviceWork: @Sendable @MainActor () async -> Void
  /// Makes sure a privacy level is stored before setup completes; false when none could be.
  private let ensureLevelChosen: @Sendable () -> Bool
  let clock: any Clock<Duration>
  let log: NyxLog

  /// Serialises the moves of the session: a PIN (`startSession()`), a logout, and the close after
  /// a lock. Without it, a PIN entered while a close is tearing the session down could see
  /// `isAuthenticated` turn true and then false again behind the chat list.
  private let sessionLock = AsyncLock()

  /// What a PIN launched (the Navia initialise and the notification permission request: Android's
  /// `scope`) and the teardown of the current lock (Android's `lockTeardown`, on its own
  /// `lockScope`), until the next PIN or logout cancels them.
  private struct Jobs: Sendable {
    var nextJob = 0
    var scope: [Int: Task<Void, Never>] = [:]
    var lockTeardown: Task<Void, Never>?
    /// The scope jobs and teardowns that have not finished yet.
    var running = 0
  }

  private let jobs = OSAllocatedUnfairLock(initialState: Jobs())

  private let setupCompleted = StateCell(false)

  /// True from a PIN until the session closes: at logout, and right after the app lock. The
  /// socket's starter connects and disconnects the socket on it.
  private let authenticated = StateCell(false)

  /// True from the app-lock deadline (`onLocked()`) until the next PIN or logout. While it is true
  /// the session is not usable and the UI is generic.
  private let locked = StateCell(false)

  /// True from a park that left a ticket until the ticket is redeemed or given up.
  private let parked = StateCell(false)

  public convenience init(
    naviaInitializer: NaviaInitializer,
    disconnectWebSocketUseCase: @escaping @Sendable () -> DisconnectWebSocketUseCase,
    removePushRegistration: @escaping @Sendable () -> RemovePushRegistrationUseCase,
    requestNotificationPermission: RequestNotificationPermissionUseCase,
    clearIncomingNotifications: ClearIncomingNotificationsUseCase,
    appLockCleanups: @escaping @Sendable () throws -> [any AppLockCleanup],
    attachmentTransfers: @escaping @Sendable () -> any AttachmentTransferRepository,
    keyGate: KeyGate,
    databaseLock: any DatabaseLock,
    ticket: any SessionTicket,
    stopDeviceWork: @escaping @Sendable @MainActor () async -> Void = {},
    ensureLevelChosen: @escaping @Sendable () -> Bool = { true }
  ) {
    self.init(
      naviaInitializer: naviaInitializer,
      disconnectWebSocketUseCase: disconnectWebSocketUseCase,
      removePushRegistration: removePushRegistration,
      requestNotificationPermission: requestNotificationPermission,
      clearIncomingNotifications: clearIncomingNotifications,
      appLockCleanups: appLockCleanups,
      attachmentTransfers: attachmentTransfers,
      keyGate: keyGate,
      databaseLock: databaseLock,
      ticket: ticket,
      stopDeviceWork: stopDeviceWork,
      ensureLevelChosen: ensureLevelChosen,
      clock: ContinuousClock(),
      log: NyxLog(.lock)
    )
  }

  init(
    naviaInitializer: NaviaInitializer,
    disconnectWebSocketUseCase: @escaping @Sendable () -> DisconnectWebSocketUseCase,
    removePushRegistration: @escaping @Sendable () -> RemovePushRegistrationUseCase,
    requestNotificationPermission: RequestNotificationPermissionUseCase,
    clearIncomingNotifications: ClearIncomingNotificationsUseCase,
    appLockCleanups: @escaping @Sendable () throws -> [any AppLockCleanup],
    attachmentTransfers: @escaping @Sendable () -> any AttachmentTransferRepository,
    keyGate: KeyGate,
    databaseLock: any DatabaseLock,
    ticket: any SessionTicket,
    stopDeviceWork: @escaping @Sendable @MainActor () async -> Void = {},
    ensureLevelChosen: @escaping @Sendable () -> Bool = { true },
    clock: any Clock<Duration>,
    log: NyxLog
  ) {
    self.naviaInitializer = naviaInitializer
    self.disconnectWebSocketUseCase = disconnectWebSocketUseCase
    self.removePushRegistration = removePushRegistration
    self.requestNotificationPermission = requestNotificationPermission
    self.clearIncomingNotifications = clearIncomingNotifications
    self.appLockCleanups = appLockCleanups
    self.attachmentTransfers = attachmentTransfers
    self.keyGate = keyGate
    self.databaseLock = databaseLock
    self.ticket = ticket
    self.stopDeviceWork = stopDeviceWork
    self.ensureLevelChosen = ensureLevelChosen
    self.clock = clock
    self.log = log
  }

  // MARK: - State

  /// Whether the user has completed setup: Android's `isSetupCompleted` value.
  public var isSetupCompleted: Bool { setupCompleted.value }

  /// The setup state first, then each change: Android's `isSetupCompleted` flow.
  public func observeIsSetupCompleted() -> AsyncStream<Bool> { setupCompleted.observe() }

  /// Whether a session a PIN opened is still open: Android's `isAuthenticated` value.
  public var isAuthenticated: Bool { authenticated.value }

  /// The authentication state first, then each change: Android's `isAuthenticated` flow.
  public func observeIsAuthenticated() -> AsyncStream<Bool> { authenticated.observe() }

  /// Whether a PIN holds the session open and nothing has locked it since, as it is, then each
  /// change. `observeIsAuthenticated()` stays true after a lock whose close waits for a backup.
  public func observeIsUnlocked() -> AsyncStream<Bool> {
    observeAll([authenticated, locked]) { [authenticated, locked] in
      authenticated.value && !locked.value
    }
  }

  /// Whether the session is locked: Android's `isLocked` value.
  public var isLocked: Bool { locked.value }

  /// The lock state first, then each change.
  public func observeIsLocked() -> AsyncStream<Bool> { locked.observe() }

  /// Whether the session is parked: locked and closed, with a ticket a return inside the lock
  /// deadline resumes it from.
  public var isParked: Bool { parked.value }

  /// The park state first, then each change: the login screen waits on it before it asks for the
  /// PIN.
  public func observeIsParked() -> AsyncStream<Bool> { parked.observe() }

  /// The lock and the park as one state, as they are now.
  public var lockState: SessionLock { Self.lockState(locked: locked, parked: parked) }

  private static func lockState(locked: StateCell<Bool>, parked: StateCell<Bool>) -> SessionLock {
    let wasLocked = locked.value
    let isParked = parked.value
    // Locked on both sides of the park's read, as a resume clears one after the other
    let isLocked = wasLocked && locked.value
    return !isLocked ? .open : isParked ? .parked : .locked
  }

  /// The lock and the park as one state: as it is, then each change. A ring outlives a park and
  /// not a lock.
  public func observeSessionLock() -> AsyncStream<SessionLock> {
    observeAll([locked, parked]) { [locked, parked] in
      Self.lockState(locked: locked, parked: parked)
    }
  }

  /// `observeSessionLock()` with the PIN in it, for what only a session may count: `.open` while
  /// a PIN holds it open, `.parked` while a park does, through its resume, and `.locked` for every
  /// other state, the one before the first PIN too.
  public func observeSession() -> AsyncStream<SessionLock> {
    observeAll([authenticated, locked, parked]) { [authenticated, locked, parked] in
      authenticated.value && !locked.value ? .open : parked.value ? .parked : .locked
    }
  }

  /// `combined` as it is, then each time a change of one of the cells changes it.
  private func observeAll<Value: Sendable & Equatable>(
    _ cells: [StateCell<Bool>], _ combined: @escaping @Sendable () -> Value
  ) -> AsyncStream<Value> {
    let (stream, continuation) = AsyncStream.makeStream(of: Value.self)
    let (changes, changed) = AsyncStream.makeStream(of: Void.self)
    let task = Task {
      await withTaskGroup(of: Void.self) { group in
        for values in cells.map({ $0.observe() }) {
          group.addTask { for await _ in values { changed.yield() } }
        }
        var last: Value?
        for await _ in changes {
          let value = combined()
          if value != last { continuation.yield(value) }
          last = value
        }
        group.cancelAll()
      }
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }

  /// Whether the app is in an authenticated state where Navia should be available: setup is
  /// completed and a PIN opened the session.
  public func isFullyAuthenticated() -> Bool { setupCompleted.value && authenticated.value }

  /// True while a session a PIN opened runs unlocked with Navia open: fully authenticated, not
  /// locked, and Navia initialised. The app lock observer's `isSessionUsable` adds the lock
  /// deadline to it (`docs/protocols/push.md`, "What a woken app does").
  public func isSessionOpen() -> Bool {
    isFullyAuthenticated() && !locked.value && naviaInitializer.isNaviaReady
  }

  /// True from a lock until the next PIN or logout: the session is closing or closed, and nothing
  /// new should start on it. Navia plays no part, so a session at login, with Navia still opening,
  /// is not closing.
  public func isClosingAfterLock() -> Bool { locked.value }

  /// Sets the setup state; called at app start when the user completed setup before.
  public func setSetupCompletedState(_ completed: Bool) {
    setupCompleted.value = completed
  }

  /// The current Navia state, for the UI.
  public var naviaState: NaviaInitializer.NaviaState { naviaInitializer.naviaState }

  /// The Navia state first, then each change, for the UI.
  public func observeNaviaState() -> AsyncStream<NaviaInitializer.NaviaState> {
    naviaInitializer.observeNaviaState()
  }

  /// Returns once Navia is open, the point from which `isSessionOpen()` can hold: the work a PIN
  /// starts that needs the session waits on it (`SessionOpenWaiting`).
  ///
  /// - Throws: `CancellationError` when the caller is cancelled first.
  public func waitUntilSessionOpen() async throws {
    try await naviaInitializer.waitUntilInitialized()
  }

  // MARK: - The PIN and the logout

  /// Run once a session has started, before the call that started it returns.
  @MainActor private var sessionStarted: (@MainActor @Sendable () -> Void)?

  /// Sets what runs once a session has started, in place of what was set before: the app lock
  /// closes one that starts in a process it is about to lose.
  @MainActor
  public func onSessionStarted(_ action: @escaping @MainActor @Sendable () -> Void) {
    sessionStarted = action
  }

  /// Called when the user completes the whole setup flow, from About You: Welcome, PIN
  /// setup, biometrics, About You. The PIN setup loaded the data keys into the
  /// `KeyGate`.
  ///
  /// Runs to its end whatever becomes of the caller, for the reason given at `onLoginSuccess()`.
  ///
  /// A phone with no privacy level (an archive that carried none) takes Maximum here, so setup
  /// never completes without one.
  ///
  /// - Throws: `PrivacyLevelNotStoredError` when no level could be stored, `KeyGateNoKeysError`
  ///   when the gate holds no keys, and what opening the database throws; the session is not
  ///   started then, and the gate is closed.
  @MainActor
  public func onSetupCompleted() async throws {
    log.debug("Setup completed")
    try await underSessionLock { [self] in
      guard ensureLevelChosen() else {
        keyGate.close()
        throw PrivacyLevelNotStoredError()
      }
      try await startSession(mustExist: false)
    }

    // Initialise Navia now that setup is completed: the user is authenticated.
    sessionDidStart()
  }

  /// Called when the user logs in with the PIN or biometrics, after its unlock loaded the data
  /// keys into the `KeyGate`. The login screen goes through `unlockAndStartSession(unlock:opened:)`
  /// instead, which also puts the unlock inside the session lock.
  ///
  /// A PIN that was accepted opens the session whatever becomes of the caller. The start waits on
  /// the session lock while the close of a lock still holds it, and a caller's task can end in
  /// that wait: the login screen's, once the navigation to the chat list takes it away. A start
  /// cut short there would leave the chat list with no session and no lock, and every later
  /// deadline would find no session to lock. So the whole start runs to its end: the session, then
  /// the Navia initialise (with the attachment transfers' PIN after it), which runs on a task of its
  /// own, where the next lock can still cancel it, and the start does not wait for it.
  ///
  /// - Throws: `KeyGateNoKeysError` when the gate holds no keys, and what opening the database
  ///   throws; the session is not started then, and the gate is closed.
  @MainActor
  public func onLoginSuccess() async throws {
    log.debug("Login successful")
    try await startSessionUnderLock {}

    // Initialise Navia now that the login succeeded.
    sessionDidStart()
  }

  /// Opens the vault and starts the session as one step under the session lock: `unlock` runs the
  /// PIN or biometric unlock, which loads the data keys into the `KeyGate`, and when `opened` says
  /// it succeeded the session starts before the lock is released (`startSession()`), then Navia
  /// initialises as at `onLoginSuccess()`.
  ///
  /// The unlock is inside the lock because a lock's teardown closes the gate and wipes its keys
  /// under the same lock (`endSession(event:)`): were the keys loaded first, a teardown that got
  /// the lock between the unlock and the start would wipe them, and the start would find none. A
  /// teardown that waits for this one finds the session unlocked and does nothing; one that wins
  /// the lock finishes first and the unlock then loads the keys again. A failed unlock leaves the
  /// teardown to run when it gets the lock.
  ///
  /// `wanted` is asked once the unlock has succeeded. False, from a PIN pad that has gone
  /// meanwhile, starts no session and leaves a locked one locked; the keys the unlock loaded are
  /// dropped, unless a session still holds them.
  ///
  /// Runs to its end whatever becomes of the caller, for the reason given at `onLoginSuccess()`.
  ///
  /// - Returns: what `unlock` returned.
  /// - Throws: what `unlock` throws, and what starting the session throws (`onLoginSuccess()`).
  @MainActor
  public func unlockAndStartSession<Outcome: Sendable>(
    unlock: @escaping @MainActor @Sendable () async throws -> Outcome,
    opened: @escaping @Sendable (Outcome) -> Bool,
    wanted: @escaping @MainActor @Sendable () -> Bool = { true }
  ) async throws -> Outcome {
    let (outcome, started) = try await underSessionLock { [self] in
      let outcome: Outcome
      do {
        outcome = try await unlock()
      } catch {
        wipeKeysOfUnopenedGate()
        throw error
      }
      let starts = opened(outcome) && wanted()
      if starts {
        try await startSession(mustExist: true)
      } else {
        wipeKeysOfUnopenedGate()
      }
      return (outcome, starts)
    }
    if started {
      log.debug("Login successful")
      sessionDidStart()
    }
    return outcome
  }

  /// Runs `body` holding the session lock, then releases it. The lock is taken without letting the
  /// caller's cancellation cut the wait short, and `body` runs on a task of its own, which the
  /// caller's cancellation does not reach, so it runs to its end whatever becomes of the caller.
  @MainActor
  private func underSessionLock<Outcome: Sendable>(
    _ body: @escaping @MainActor @Sendable () async throws -> Outcome
  ) async throws -> Outcome {
    await lockSessionWhateverTheCaller()
    defer { sessionLock.unlock() }
    return try await Task { @MainActor in try await body() }.value
  }

  /// Wipes the keys an unlock loaded into a gate that is not open: an unlock that failed on a step
  /// after it loaded them, or that says no session is to open, must leave a closed gate holding
  /// nothing. An open gate belongs to a session that is running, and is left to its close.
  private func wipeKeysOfUnopenedGate() {
    if !keyGate.isOpen { keyGate.close() }
  }

  /// Starts the session under the session lock, after `before` has run in it.
  @MainActor
  private func startSessionUnderLock(
    before: @escaping @MainActor @Sendable () -> Void
  ) async throws {
    try await underSessionLock { [self] in
      before()
      try await startSession(mustExist: true)
    }
  }

  /// Called when the user logs out.
  ///
  /// The attachment transfers stop first, as at the lock (`stopAttachmentTransfersAtLogout()`).
  /// The push registration goes next, while the socket is still up
  /// (`removePushRegistrationAtLogout()`). The mediator socket goes down before Navia is closed;
  /// see `endSession(event:)`.
  ///
  /// What a PIN launched and has not finished is cancelled as the logout starts, before the
  /// transfers stop, and again as the session ends: the transfers' stop lets the main actor go,
  /// and an initialise queued just before would start in that window and open Navia again. Android
  /// cancels it only as the session ends, since nothing before that lets its main thread go.
  ///
  /// "New message" (of a chat or a whistle) and "New connection" belong to the account that
  /// logs out, so they leave Notification Center with it. They are taken out after the session has
  /// ended, so one posted while the socket was still going down goes too, and they go even when
  /// the end throws. Only the logout takes them out; the lock leaves them (`onSessionClosed()`).
  ///
  /// - Throws: `CancellationError` when the caller is cancelled while another move of the session
  ///   holds the session lock, and nothing is logged out then; or when the socket's disconnect
  ///   throws one, after the database and Navia are closed all the same.
  @MainActor
  public func onLogout() async throws {
    log.debug("User logged out")
    try await logOut(waitsForPushRemoval: true)
  }

  @MainActor
  private func logOut(waitsForPushRemoval: Bool) async throws {
    try await sessionLock.lock()
    defer { sessionLock.unlock() }
    discardTicket()
    cancelLockTeardown()
    locked.value = false
    cancelPendingNaviaInitialization()
    defer { clearIncomingNotifications(Set(NotificationKind.allCases)) }
    // A running device transfer or backup write ends before its data goes
    await stopDeviceWork()
    await stopAttachmentTransfersAtLogout()
    let pushRemoval = removePushRegistrationAtLogout()
    if waitsForPushRemoval { await pushRemoval.value }
    try await endSession(event: "logout")
  }

  /// Called when the join of a linked device is given up. The join opened the session before its
  /// code (`onSetupCompleted()`), so it ends as at a logout: the next setup makes new data keys and
  /// an account of its own, and the push registration of this one would count for it. The session
  /// ends without waiting for the push removal, which can take long with no network: no contact has
  /// this account yet, so an unregister that does not get out costs nothing. The setup state goes
  /// last, since a session that is open without it cannot lock.
  @MainActor
  public func onSetupAbandoned() async {
    // On a task of its own, so it throws only once the session has ended
    try? await Task { try await logOut(waitsForPushRemoval: false) }.value
    setupCompleted.value = false
  }

  /// Stops the attachment transfers (`AttachmentTransferRepository.stopAtLogout()`,
  /// `docs/protocols/attachments.md`, "On the device"): the lock's cleanup stops them at the lock,
  /// and a logout is the other end of a session, so no chunk goes up and no row is written once it
  /// has begun. It runs to its end whatever becomes of the logout's caller, like the push removal
  /// after it, so the session end always follows. A failure is logged by its type and does not stop
  /// the logout.
  @MainActor
  private func stopAttachmentTransfersAtLogout() async {
    let attachmentTransfers = attachmentTransfers
    // On a task of its own, which the caller's cancellation does not reach.
    let stopped = await Task { try await attachmentTransfers().stopAtLogout() }.result
    if case .failure(let error) = stopped {
      // The type only: the message of a failure can carry identifiers.
      log.error("Attachment transfers not stopped at logout: \(errorTypeName(error))")
    }
  }

  /// Takes this install's push registration away (`docs/protocols/push.md`, "Registration"):
  /// `push-unregister` while the socket is up, then the push token, both device push keys and the
  /// push state, whatever the mediator answered. It runs to its end whatever becomes of the
  /// logout's caller, so the session end that follows it always runs, and it is bounded by the
  /// registrar's own wait. It never throws.
  @MainActor
  private func removePushRegistrationAtLogout() -> Task<Void, Never> {
    let removePushRegistration = removePushRegistration()
    // On a task of its own, which the caller's cancellation does not reach.
    return Task { await removePushRegistration() }
  }

  // MARK: - The lock

  /// The first half of the app lock (`docs/protocols/push.md`, "What a woken app does"): the lock
  /// deadline has passed.
  ///
  /// Synchronous, so the caller can tell at once whether the session was still open, and so every
  /// later caller sees `isLocked` and gets false. It
  /// - marks the session locked, so `isSessionOpen()` is false from here on;
  /// - cancels what a PIN launched and has not finished: the Navia initialise, with the attachment
  ///   transfers' PIN after it, and the notification permission request. Cancelled here rather
  ///   than in the close, so an initialise queued before the close never starts;
  /// - starts the teardown on the main actor: the `AppLockCleanup` set and, without waiting for
  ///   the cleanups to finish, `onSessionClosed()`, which waits for `work` to be idle first: a
  ///   backup or a transfer that is running keeps the keys and the database until it ends. A PIN
  ///   entered or a logout in the meantime drops that close, and any cleanup still running.
  ///
  /// The message notifications stay in Notification Center through the lock, its cleanups and its
  /// close (`onSessionClosed()`); only `onLogout()` takes them out.
  ///
  /// Switching the UI to the login screen is the caller's half: the app lock observer navigates
  /// when this returns true.
  ///
  /// Safe to call from any thread.
  ///
  /// - Returns: true when this call locked the session; false when no session is open
  ///   (onboarding, the login screen, a closed session) or it is locked already.
  @discardableResult
  public func onLocked() -> Bool { onLocked(closeAfter: nil) }

  /// `onLocked()` with the close of the session held back until `work` is idle.
  ///
  /// Every call gives up the ticket of a park, whether it locks or not: the deadline, a duress
  /// PIN and the presence erase all come through here, and none may leave a session that resumes
  /// with no PIN. A call that finds the session locked gives it up again after: a park on another
  /// thread may have won the lock with a ticket it issued after the first discard.
  @discardableResult
  public func onLocked(closeAfter work: BackupWorkHold?) -> Bool {
    discardTicket()
    if lock(closeAfter: work) { return true }
    discardTicket()
    return false
  }

  /// The lock of `onLocked(closeAfter:)`, without the ticket's discard: the park's own.
  private func lock(closeAfter work: BackupWorkHold?) -> Bool {
    if !isFullyAuthenticated() { return false }
    if !locked.compareAndSet(expected: false, newValue: true) { return false }

    log.info("Session locked")
    cancelPendingNaviaInitialization()
    jobs.withLock { jobs in
      jobs.running += 1
      jobs.lockTeardown = Task { @MainActor [self] in
        await withTaskGroup(of: Void.self) { cleanups in
          startLockCleanups(in: &cleanups)
          await work?.untilIdle()
          await closeSessionAfterLock()
        }
        self.jobs.withLock { $0.running -= 1 }
      }
    }
    return true
  }

  /// Parks the session before iOS suspends the app (`docs/parity.md`, IA2): seals a copy of the
  /// data keys into the ticket, then locks exactly as `onLocked(closeAfter:)` does, so the close
  /// that follows wipes the gate, closes the database and drops Navia. A process suspended after
  /// it holds only the ticket's key. `resumeParked()` reopens the session from the ticket.
  ///
  /// A ticket that cannot be issued still locks: the return then asks for the PIN. A lock that
  /// finds no open session gives the ticket up again.
  ///
  /// - Returns: true when this call locked the session, as `onLocked(closeAfter:)`.
  @discardableResult
  public func park(closeAfter work: BackupWorkHold?) -> Bool {
    if !isFullyAuthenticated() || locked.value { return false }
    var issued = false
    do {
      let keys = try keyGate.snapshot()
      defer { keys.zero() }
      try ticket.issue(keys)
      issued = true
    } catch {
      // The type only: the message of a failure can carry identifiers.
      log.warning("Resume ticket not issued: \(errorTypeName(error))")
    }
    parked.value = issued
    guard lock(closeAfter: work) else {
      if issued { discardTicket() }
      return false
    }
    return true
  }

  /// Reopens a parked session from its ticket, with no PIN: the PIN login of
  /// `unlockAndStartSession(unlock:opened:)` with the redeem of the ticket in place of the vault's
  /// unlock. The ticket is spent whatever the outcome. The app lock observer calls this at the
  /// return to the foreground inside the deadline, and nothing else does.
  ///
  /// - Returns: true when the session is open again; false when no ticket was held, the ticket
  ///   held no keys this process sealed, or the presence check's erase won.
  /// - Throws: what the redeem throws, such as a Keychain refusal; the session stays locked for the
  ///   PIN.
  @MainActor
  public func resumeParked() async throws -> Bool {
    guard parked.value else { return false }
    defer { parked.value = false }
    let ticket = ticket
    let keyGate = keyGate
    let resumed: Bool
    do {
      resumed = try await unlockAndStartSession(
        unlock: {
          guard let keys = try await ticket.redeem() else { return false }
          keyGate.load(keys)
          return true
        },
        opened: { $0 })
    } catch {
      // The type only: the message of a failure can carry identifiers.
      log.warning("Parked session not resumed: \(errorTypeName(error))")
      throw error
    }
    if !resumed { log.info("Parked session not resumed") }
    return resumed
  }

  private func discardTicket() {
    parked.value = false
    ticket.discard()
  }

  /// Runs every `AppLockCleanup` once: each one's `onLocked()` here, in turn, before the close,
  /// and its `finishAfterLock()` as a child task of the lock's teardown, so a PIN or a logout that
  /// cancels the teardown cancels the cleanups still running too. Returns without waiting for
  /// those (R7: the close follows the lock at once).
  ///
  /// A cleanup that throws is logged by its type and stops neither the others nor the close. So is
  /// one that throws a `CancellationError` of its own, such as a timeout inside it, while the
  /// teardown is still running; the teardown's own cancellation ends it quietly. A set that cannot
  /// be built is logged the same way, and the close still runs.
  @MainActor
  private func startLockCleanups(in group: inout TaskGroup<Void>) {
    let cleanups: [any AppLockCleanup]
    do {
      cleanups = try appLockCleanups()
    } catch {
      // The type only: the message of a failure can carry identifiers.
      log.warning("App lock cleanups unavailable: \(errorTypeName(error))")
      return
    }
    log.info("App lock cleanups started: \(cleanups.count)")
    for cleanup in cleanups {
      do {
        try cleanup.onLocked()
      } catch {
        log.warning("App lock cleanup failed: \(errorTypeName(error))")
        continue
      }
      group.addTask { [log] in
        do {
          try await cleanup.finishAfterLock()
        } catch let cancellation as CancellationError {
          // Quiet when the teardown itself was cancelled, by a PIN or a logout. Otherwise the
          // cancellation is the cleanup's own, such as its timeout.
          if Task.isCancelled { return }
          log.warning("App lock cleanup failed: \(errorTypeName(cancellation))")
        } catch {
          log.warning("App lock cleanup failed: \(errorTypeName(error))")
        }
      }
    }
  }

  /// Closes the session after a lock.
  ///
  /// A PIN or a logout cancels the teardown under the session lock, so the close either runs
  /// before they do or not at all. The checks under the lock catch a PIN or logout that ran before
  /// the teardown was recorded.
  @MainActor
  private func closeSessionAfterLock() async {
    do {
      try await sessionLock.lock()
    } catch {
      return
    }
    defer { sessionLock.unlock() }
    if !locked.value || !authenticated.value { return }
    try? await onSessionClosed()
  }

  /// The second half of the app lock (`docs/protocols/push.md`, "What a woken app does"): the
  /// session closes, right after `onLocked()`. Main-lane deliveries keep being stored and receipted
  /// until this runs, and none after it: `endSession(event:)` takes the socket down before Navia is
  /// closed.
  ///
  /// The message notifications stay: what arrived before the lock, or arrives over the socket
  /// until it is down, waits in Notification Center until the user is past the PIN and on the list
  /// that shows it (`docs/protocols/push.md`, "What a woken app does").
  ///
  /// The `KeyGate` closes here (`endSession(event:)`): from now on no key is derived and a closed
  /// Navia is not opened again, until the next PIN. A message whose handlers are running as the
  /// socket goes down still finishes, on the Navia that is still open (`awaitInboundHandlers(_:)`).
  ///
  /// The database closes below the stores (`DatabaseLock.closeForLock()`): it drops its
  /// passphrase here, after the wait for the inbound handlers, and the next query fails with the
  /// database's `closed` error until the next PIN, as `docs/protocols/push.md`, "What a woken app
  /// does" has it.
  ///
  /// - Throws: `CancellationError` only, from the socket's disconnect.
  @MainActor
  private func onSessionClosed() async throws {
    log.debug("Session closed after the app lock")
    try await endSession(event: "session close")
  }

  /// Returns once the close of the last lock has ended, which is later than `isAuthenticated`
  /// turning false: `endSession(event:)` flips it first, and the socket, the database passphrase
  /// and Navia go down after. Returns at once when no lock ran, or its close has ended. A close a
  /// PIN or a logout cancelled has ended too. The cleanups the lock started alongside the close
  /// are not waited for. Nyx-android's `awaitLockClose`.
  public func awaitLockClose() async {
    await jobs.withLock { $0.lockTeardown }?.value
  }

  // MARK: - The session

  /// Ends the session for a logout or after a lock: `isAuthenticated` turns false, the `KeyGate`
  /// closes and wipes the data keys, what a PIN launched is cancelled, the mediator socket goes
  /// down (`endSocketSession(_:)`), the message whose handlers are running finishes
  /// (`awaitInboundHandlers(_:)`), the database closes below the stores, and then Navia is closed.
  /// The gate closes before the socket and Navia, so a dial, a pending initialise or a message
  /// handler still running past this point cannot open Navia again. The database closes after the
  /// handlers, which write to it, and before Navia.
  ///
  /// Each step runs whatever an earlier one did: a socket disconnect that throws does not skip the
  /// close of the database, which wipes its passphrase, or the cleanup of Navia.
  ///
  /// - Throws: `CancellationError` only, from the socket's disconnect, once every step has run.
  @MainActor
  private func endSession(event: String) async throws(CancellationError) {
    authenticated.value = false
    keyGate.close()

    cancelPendingNaviaInitialization()
    let disconnectWebSocket = disconnectWebSocketUseCase()
    var cancellation: CancellationError?
    do {
      try await endSocketSession(disconnectWebSocket)
    } catch let cancelled as CancellationError {
      cancellation = cancelled
    } catch {
      // The type only: the message of a failure can carry identifiers.
      log.warning("Socket disconnect threw before Navia cleanup: \(errorTypeName(error))")
    }
    await awaitInboundHandlers(disconnectWebSocket)

    await databaseLock.closeForLock()
    log.debug("Database closed on \(event)")

    await naviaInitializer.cleanupOnLogout()
    log.debug("Navia cleaned up on \(event)")
    if let cancellation { throw cancellation }
  }

  /// Opens the session at a PIN: drops the lock of the previous session, with a close it may still
  /// be waiting to run, opens the `KeyGate`, opens the database and turns `isAuthenticated` true.
  /// Called under the session lock. The gate opens first, and the database after it, because the
  /// socket's starter dials as soon as `isAuthenticated` turns true, and the dial packs its AUTH
  /// frame with a lazy Navia open and then stores what arrives: `isAuthenticated` is true only
  /// once the database is open.
  ///
  /// When the gate holds no keys or the database does not open, the gate is closed again, which
  /// wipes the keys, and the session stays unauthenticated. A database that is damaged, or that
  /// this build cannot read, stays as it is.
  ///
  /// `mustExist` is false only for the end of setup, which a restore, a transfer and a link join
  /// come through too: they make the database. A PIN of a phone that was set up refuses a file that
  /// is missing.
  ///
  /// Every PIN flow comes through here: the login PIN and biometrics
  /// (`unlockAndStartSession(unlock:opened:)`, `onLoginSuccess()`) and the end of setup
  /// (`onSetupCompleted()`). Each stands for a finished setup, and only a session of one can lock,
  /// so the setup state is set here too: the start check of a process launched on a locked phone
  /// may not have answered yet.
  ///
  /// - Throws: `KeyGateNoKeysError` when the gate holds no keys, and what opening the database
  ///   throws; the setup state is as it was then.
  @MainActor
  private func startSession(mustExist: Bool) async throws {
    // What a park or a process before this one left; a resume has spent its ticket already
    ticket.discard()
    cancelLockTeardown()
    locked.value = false
    let wasCompleted = setupCompleted.value
    setupCompleted.value = true
    do {
      try keyGate.open()
      try await databaseLock.openForSession(mustExist: mustExist)
    } catch {
      keyGate.close()
      // The lock's close may have been waiting, and this start cancelled it: the database goes
      // here, and a session still counted open locks again, so something closes it
      await databaseLock.closeForLock()
      _ = lock(closeAfter: nil)
      setupCompleted.value = wasCompleted
      throw error
    }
    authenticated.value = true
    parked.value = false
  }

  private func cancelLockTeardown() {
    jobs.withLock { jobs in
      defer { jobs.lockTeardown = nil }
      return jobs.lockTeardown
    }?.cancel()
  }

  /// Cancels what a PIN launched and has not finished: the Navia initialise, with the attachment
  /// transfers' PIN that runs inside it, and the notification permission request.
  ///
  /// Called at the lock, at the start of a logout, and again before the socket goes down and Navia
  /// is closed. Without it, an initialise still queued on the main actor (the lock landed before
  /// the launched task ran) or not yet at Navia's own lock would run after the close and open
  /// Navia behind the login screen. A cancelled initialise either never starts or stops at its
  /// next suspension point, and one that already holds Navia's lock keeps the close waiting until
  /// it lets go, so the close then destroys whatever it opened. The next login launches afresh.
  ///
  /// The notification permission request records itself only right before it raises the dialog,
  /// so one cancelled before that asks at the next Home; the transfers' PIN, with its sweep, runs
  /// again at the next PIN.
  private func cancelPendingNaviaInitialization() {
    for job in jobs.withLock({ Array($0.scope.values) }) { job.cancel() }
  }

  /// Launches `body` on the main actor as a job a lock or a logout can cancel; a job cancelled
  /// before it started does not run `body` at all.
  @MainActor
  private func launchInScope(_ body: @escaping @MainActor @Sendable () async -> Void) {
    jobs.withLock { jobs in
      let id = jobs.nextJob
      jobs.nextJob += 1
      jobs.running += 1
      jobs.scope[id] = Task { @MainActor [self] in
        if !Task.isCancelled { await body() }
        self.jobs.withLock { jobs in
          jobs.scope[id] = nil
          jobs.running -= 1
        }
      }
    }
  }

  /// What a session that has started sets going, before the call that started it returns: a lock
  /// that takes it here cancels the initialise again.
  @MainActor
  private func sessionDidStart() {
    initializeNaviaIfNeeded()
    sessionStarted?()
  }

  /// Starts the Navia initialise when setup is completed and the user is authenticated.
  @MainActor
  private func initializeNaviaIfNeeded() {
    if setupCompleted.value && authenticated.value {
      log.debug("Conditions met for Navia initialization")

      launchInScope { [self] in
        do {
          if try await naviaInitializer.initializeForAuthenticatedUser() {
            log.debug("Navia initialized successfully after authentication")
            if !Task.isCancelled { await rescheduleAttachmentTransfers() }
          } else {
            log.error("Failed to initialize Navia after authentication")
          }
        } catch is CancellationError {
          // A lock or a logout cancelled it; not a failure.
        } catch {
          // The type only: the message of a failure can carry identifiers.
          log.error("Error initializing Navia: \(errorTypeName(error))")
        }
      }
    } else {
      log.debug(
        "Conditions not met for Navia initialization - setupCompleted: \(setupCompleted.value), "
          + "authenticated: \(authenticated.value)")
    }
  }

  /// Home shows, with setup and the subscription offer behind the person: asks for the notification
  /// permission (`RequestNotificationPermissionUseCase`), in the background and on the session's
  /// scope, so a lock cancels it. The use case asks once per install, so every later Home does
  /// nothing.
  @MainActor
  public func onHomeShown() {
    launchInScope { [self] in
      do {
        switch try await requestNotificationPermission(.init(trigger: .home)) {
        case .requested:
          log.debug("Notification permission requested at Home")
        case .alreadyRequested, .notNeeded, .pushOff:
          break
        }
      } catch is CancellationError {
        // A lock or a logout cancelled it; not a failure.
      } catch {
        // The type only: the message of a failure can carry identifiers.
        log.error("Notification permission request failed: \(errorTypeName(error))")
      }
    }
  }

  /// Hands the transfer layer the PIN (`AttachmentTransferRepository.rescheduleAfterPin()`,
  /// `docs/protocols/attachments.md`, "On the device"): its stale sweep, which deletes the
  /// attachment files no row owns and marks the messages past their replay window, and the
  /// transfers left unfinished. A task the system started in a process with no session ended
  /// without doing anything; every PIN asks for what is left. Called once the PIN's Navia
  /// initialise has succeeded, so the session is usable and a task scheduled here finds it so when
  /// it starts, and inside the initialise's job, so a lock cancels it.
  private func rescheduleAttachmentTransfers() async {
    do {
      try await attachmentTransfers().rescheduleAfterPin()
    } catch is CancellationError {
      // A lock or a logout cancelled it; not a failure.
    } catch {
      // The type only: the message of a failure can carry identifiers.
      log.error("Attachment transfers not rescheduled: \(errorTypeName(error))")
    }
  }

  /// Takes the session lock without letting the caller's cancellation cut the wait short.
  @MainActor
  private func lockSessionWhateverTheCaller() async {
    if sessionLock.tryLock() { return }
    let sessionLock = sessionLock
    // On a task of its own, which nothing cancels, so `lock()` returns holding the lock.
    await Task { @MainActor in try? await sessionLock.lock() }.value
  }

  // MARK: - Test hooks

  /// Calls `action` with each new `isAuthenticated` value before the write that set it returns,
  /// for the tests that check what else holds at the moment of the flip.
  func onAuthenticatedChange(_ action: @escaping @Sendable (Bool) -> Void) {
    authenticated.onEachChange(action)
  }

  /// The jobs a PIN launched and the lock teardowns that have not finished yet.
  var runningJobCount: Int { jobs.withLock { $0.running } }
}

extension AuthenticationStateManager: SessionOpenWaiting {}
