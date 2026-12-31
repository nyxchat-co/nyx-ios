import NyxDomain
import NyxNetwork

/// The domain's view of the main account's route: the store's level and the controller that moves
/// the socket, the transfers and Tor with it.
public final class MediatorRouteRepositoryImpl: MediatorRouteRepository {
  private let store: MediatorRouteStore
  private let controller: MediatorRouteController

  public init(store: MediatorRouteStore, controller: MediatorRouteController) {
    self.store = store
    self.controller = controller
  }

  public var privacyLevel: PrivacyLevel { store.privacyLevel }

  public var isTorForAll: Bool { store.isTor }

  public var isLevelKnown: Bool { store.isLevelKnown }

  public func storeRaise() -> Bool { store.storeRaise() }

  public var isAvailable: Bool { controller.isAvailable }

  public var isLevelChosen: Bool { store.isLevelChosen }

  public func chooseInitialLevel(_ level: PrivacyLevel) -> Bool {
    store.chooseInitialLevel(level)
  }

  public func observePrivacyLevel() -> AsyncStream<PrivacyLevel> { store.observePrivacyLevel() }

  public func returnLevel() -> PrivacyLevel? { store.returnLevel() }

  public func rememberReturnLevel(_ level: PrivacyLevel) { store.rememberReturnLevel(level) }

  public func setRaisePending(_ pending: Bool) { store.setRaisePending(pending) }

  public func torForAll() -> AsyncStream<Bool> { store.observeTorForAll() }

  public func setPrivacyLevel(_ level: PrivacyLevel, leaving: PrivacyLevel?) async -> Bool {
    let from = store.privacyLevel
    switch (from.torForAll, level.torForAll) {
    case _ where from == level: return true
    case (false, _): return controller.turnOn(level: level)
    case (_, false): return await controller.turnOff(leaving: leaving)
    default: return controller.changeTorLevel(level)
    }
  }
}
