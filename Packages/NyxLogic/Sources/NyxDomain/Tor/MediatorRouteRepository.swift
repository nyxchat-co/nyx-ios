/// The person's `PrivacyLevel`, and with it how the main account reaches the mediator.
public protocol MediatorRouteRepository: Sendable {
  /// The level in force now.
  var privacyLevel: PrivacyLevel { get }

  /// Whether `privacyLevel` is one that was read or set. A stored level that cannot be read yet
  /// reads as `.maximum`, which is nobody's choice.
  var isLevelKnown: Bool { get }

  /// Writes again a raise that could not be written. Whether the level in force is the stored one.
  func storeRaise() -> Bool

  /// The level in force, the current value first and then each change.
  func observePrivacyLevel() -> AsyncStream<PrivacyLevel>

  /// Whether all chats go through Tor, the current value first and then each change: every level
  /// above `.standard`.
  func torForAll() -> AsyncStream<Bool>

  /// Whether all chats go through Tor now.
  var isTorForAll: Bool { get }

  /// Whether a level has been picked. Until then `privacyLevel` reads as `.maximum`, and the socket
  /// and Tor wait.
  var isLevelChosen: Bool { get }

  /// Stores the first choice of a level, which `setPrivacyLevel(_:)` does not for the level an
  /// unchosen account already reads as. Nothing is running yet that has to move with it.
  ///
  /// - Returns: whether the choice is stored.
  func chooseInitialLevel(_ level: PrivacyLevel) -> Bool

  /// Whether this build can offer the levels above standard: it carries a mediator onion address.
  /// Without one the setting is hidden.
  var isAvailable: Bool { get }

  /// `leaving` is the level the person leaves through the offer of Standard: the same write that
  /// stores `level` keeps it as the way back (`returnLevel()`).
  ///
  /// Moves to `level`: stores it, then moves the socket to the new route at once when the route
  /// changes. Leaving the clearnet stops every clearnet request of the app first. Chats that
  /// already have a mailbox stay on it whatever the level.
  ///
  /// - Returns: whether the choice was stored. False leaves the level as it was for an unavailable
  ///   build (it cannot go up) and for a lowering that could not be written; a raise that could
  ///   not be written holds for this run of the app all the same, and a restart would not keep it.
  func setPrivacyLevel(_ level: PrivacyLevel, leaving: PrivacyLevel?) async -> Bool

  /// A raise of the level starts (`true`) or is over, done or not. While it is on, nothing that only
  /// Standard may do is done, whatever the level still reads as.
  func setRaisePending(_ pending: Bool)

  /// The level the person left through the offer of Standard, while the level is still Standard,
  /// or nil. Reads the encrypted preferences: ask only past the PIN.
  func returnLevel() -> PrivacyLevel?

  /// Remembers that the person came to Standard from `level` through the offer. Any later change
  /// of the level forgets it.
  func rememberReturnLevel(_ level: PrivacyLevel)
}

extension MediatorRouteRepository {
  /// A change of the level that leaves no way back.
  public func setPrivacyLevel(_ level: PrivacyLevel) async -> Bool {
    await setPrivacyLevel(level, leaving: nil)
  }
}
