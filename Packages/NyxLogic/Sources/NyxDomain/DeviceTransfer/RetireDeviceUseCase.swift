import NyxFoundation

/// The logout's teardown that retiring a phone starts with: `AuthenticationStateManager.onLogout()`.
public protocol SessionTeardown: Sendable {
  /// Stops the attachment transfers, removes the push registration, closes the key gate, the
  /// socket and Navia, and clears the notifications.
  @MainActor
  func onLogout() async throws
}

extension AuthenticationStateManager: SessionTeardown {}

/// Takes this phone out of service after its account moved to another one, then opens Welcome.
///
/// In order: the logout's teardown (`SessionTeardown.onLogout()`), the socket once more, then the
/// wipe (`DeviceWipe`), the note Welcome shows (`ErasedNoticeStore`) and the route to Welcome
/// (`ErasedPhoneRouting`, where Android restarts the app). A teardown step that fails is logged and
/// skipped: the wipe is what matters, and it works with the key gate closed.
///
/// It runs in a task of its own, so a lock, a screen closing or a cancelled caller cannot cancel it
/// half way: a half-erased phone is worse than either state. A failing wipe reaches the caller and
/// nothing is routed, so the screen can offer a retry.
public struct RetireDeviceUseCase: Sendable {
  private let teardown: any SessionTeardown
  private let disconnectWebSocket: any NoParamsUseCase<AppResult<Void>>
  private let wipe: any DeviceWipe
  private let erasedNotice: any ErasedNoticeStore
  private let routing: any ErasedPhoneRouting
  private let log: NyxLog

  public init(
    teardown: any SessionTeardown,
    disconnectWebSocket: any NoParamsUseCase<AppResult<Void>>,
    wipe: any DeviceWipe,
    erasedNotice: any ErasedNoticeStore,
    routing: any ErasedPhoneRouting
  ) {
    self.init(
      teardown: teardown, disconnectWebSocket: disconnectWebSocket, wipe: wipe,
      erasedNotice: erasedNotice, routing: routing, log: NyxLog(.backup))
  }

  init(
    teardown: any SessionTeardown,
    disconnectWebSocket: any NoParamsUseCase<AppResult<Void>>,
    wipe: any DeviceWipe,
    erasedNotice: any ErasedNoticeStore,
    routing: any ErasedPhoneRouting,
    log: NyxLog
  ) {
    self.teardown = teardown
    self.disconnectWebSocket = disconnectWebSocket
    self.wipe = wipe
    self.erasedNotice = erasedNotice
    self.routing = routing
    self.log = log
  }

  /// - Parameter notice: whether Welcome shows the note after the erase; a deleted account leaves
  ///   none.
  /// - Throws: what the wipe throws. A caller that is cancelled while the erase runs still waits
  ///   for it to end, which the erase does whatever becomes of the caller.
  public func callAsFunction(notice: Bool = true) async throws {
    let retiring = Task { try await retire(notice: notice) }
    try await retiring.value
  }

  private func retire(notice: Bool) async throws {
    do {
      try await teardown.onLogout()
    } catch {
      log.warning("Logout teardown incomplete: \(errorTypeName(error))")
    }
    do {
      if case .error = try await disconnectWebSocket() {
        log.warning("Socket not disconnected")
      }
    } catch {
      log.warning("Socket not disconnected: \(errorTypeName(error))")
    }
    try await wipe.wipe()
    if notice { erasedNotice.mark(.moved) }
    routing.routeToWelcome()
  }
}
