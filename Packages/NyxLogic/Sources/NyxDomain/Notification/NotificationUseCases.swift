/// Takes the notifications of the given kinds out of Notification Center (`docs/protocols/push.md`,
/// "What a woken app does"): nyx-android's `ClearIncomingNotificationsUseCase`. Each stays until
/// the user opens the list that shows it, so the chat list runs this for the chat kind and "New
/// connection" each time it is on screen, and the Whistles tab for the whistle kind. A logout runs
/// it for every kind, so the account's notifications go with it. The app lock does not run it (R7).
public struct ClearIncomingNotificationsUseCase: SyncUseCase {
  private let clearer: any IncomingNotificationsClearer

  public init(clearer: any IncomingNotificationsClearer) {
    self.clearer = clearer
  }

  /// `IncomingNotificationsClearer.clearIncoming(_:)` for `params`, which never throws.
  public func callAsFunction(_ params: Set<NotificationKind>) {
    clearer.clearIncoming(params)
  }
}

/// What the system lets the app show, for Settings (`docs/protocols/push.md`, "Registration"):
/// nyx-android's `GetNotificationAccessUseCase`. Settings reads it again each time it comes back to
/// the front, because the user allows notifications in the system's own settings. iOS has no
/// full-screen intent permission, so `NotificationAccess.fullScreenIntentBlocked` is false there.
public struct GetNotificationAccessUseCase: NoParamsUseCase {
  private let repository: any NotificationAccessRepository

  public init(repository: any NotificationAccessRepository) {
    self.repository = repository
  }

  /// `NotificationAccessRepository.getAccess()`.
  ///
  /// - Throws: what the repository throws, as Android's use case lets it through.
  public func callAsFunction() async throws -> NotificationAccess {
    try await repository.getAccess()
  }
}

/// The one notification permission flow shared by `docs/protocols/push.md`,
/// `docs/protocols/attachments.md` and `docs/protocols/calls.md` (`docs/protocols/push.md`,
/// "Registration"): nyx-android's `RequestNotificationPermissionUseCase`.
///
/// The system dialog is requested once per install: the first time Home shows where the level has push,
/// and otherwise at the first transfer or the first call, which call this with their own
/// `Trigger`. Where the permission needs no request (already decided) nothing is shown and nothing
/// is recorded. The request is recorded before the dialog is raised, so a process death in between
/// never asks twice.
public struct RequestNotificationPermissionUseCase: UseCase {
  /// What asks for the permission. The raw value is the Kotlin name.
  public enum Trigger: String, Sendable, Hashable, CaseIterable {
    /// Home shows, with setup and the subscription offer behind the person; the first time asks.
    case home = "HOME"

    /// The first attachment transfer (`docs/protocols/attachments.md` A7a).
    case firstTransfer = "FIRST_TRANSFER"

    /// The first call (`docs/protocols/calls.md`, "On the device").
    case firstCall = "FIRST_CALL"

    /// The first reminder on a note.
    case firstReminder = "FIRST_REMINDER"
  }

  public struct Params: Sendable, Hashable {
    public var trigger: Trigger

    public init(trigger: Trigger) {
      self.trigger = trigger
    }
  }

  public enum Result: Sendable, Hashable {
    /// The dialog was raised.
    case requested

    /// This install asked before; the system remembers the answer.
    case alreadyRequested

    /// The user already decided, so the system would show no dialog.
    case notNeeded

    /// Home at a level without push; the first transfer or call asks instead.
    case pushOff
  }

  private let accessRepository: any NotificationAccessRepository
  private let pushAllowed: @Sendable () -> Bool
  private let prompter: any NotificationPermissionPrompter

  public init(
    accessRepository: any NotificationAccessRepository,
    pushAllowed: @escaping @Sendable () -> Bool,
    prompter: any NotificationPermissionPrompter
  ) {
    self.accessRepository = accessRepository
    self.pushAllowed = pushAllowed
    self.prompter = prompter
  }

  /// - Throws: what the repositories throw, as Android's use case lets it through.
  public func callAsFunction(_ params: Params) async throws -> Result {
    if try await accessRepository.wasPermissionRequested() { return .alreadyRequested }
    if try await !accessRepository.isPermissionRequestNeeded() { return .notNeeded }
    if params.trigger == .home, !pushAllowed() { return .pushOff }

    try await accessRepository.markPermissionRequested()
    prompter.requestNotificationPermission()
    return .requested
  }
}
