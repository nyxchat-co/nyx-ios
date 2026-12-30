/// The one tap of the offer of Standard: the person's own change of the level, as from Settings
/// (`SetPrivacyLevelUseCase`), and the way back is remembered. Only from Medium.
public struct SwitchToStandardUseCase: Sendable {
  private let routes: any MediatorRouteRepository
  private let setPrivacyLevel: SetPrivacyLevelUseCase
  private let session: any SessionUsableCheck
  private let observeStandardReturn: ObserveStandardReturnUseCase

  public init(
    routes: any MediatorRouteRepository, setPrivacyLevel: SetPrivacyLevelUseCase,
    session: any SessionUsableCheck, observeStandardReturn: ObserveStandardReturnUseCase
  ) {
    self.routes = routes
    self.setPrivacyLevel = setPrivacyLevel
    self.session = session
    self.observeStandardReturn = observeStandardReturn
  }

  /// - Returns: nil when nothing was tried: the session is locked, or the level is no longer
  ///   Medium.
  @discardableResult
  public func callAsFunction() async -> PrivacyLevelResult? {
    guard session.checkSessionUsable() else { return nil }
    let from = routes.privacyLevel
    guard from == .tor else { return nil }
    let result = await setPrivacyLevel(.standard)
    if result == .applied {
      routes.rememberReturnLevel(from)
      observeStandardReturn.switched()
    }
    return result
  }
}

/// The one tap of the way back: raises the level to the one left through the offer of Standard.
public struct ReturnFromStandardUseCase: Sendable {
  private let routes: any MediatorRouteRepository
  private let setPrivacyLevel: SetPrivacyLevelUseCase
  private let session: any SessionUsableCheck

  public init(
    routes: any MediatorRouteRepository, setPrivacyLevel: SetPrivacyLevelUseCase,
    session: any SessionUsableCheck
  ) {
    self.routes = routes
    self.setPrivacyLevel = setPrivacyLevel
    self.session = session
  }

  /// - Returns: nil when nothing was tried: the session is locked, or there is no level to go back
  ///   to.
  @discardableResult
  public func callAsFunction() async -> PrivacyLevelResult? {
    guard session.checkSessionUsable(), routes.privacyLevel == .standard,
      let level = routes.returnLevel()
    else { return nil }
    let result = await setPrivacyLevel(level)
    // Put back to Standard by the use case itself, not by the person: the way back stays
    if result == .failed { routes.rememberReturnLevel(level) }
    return result
  }
}
