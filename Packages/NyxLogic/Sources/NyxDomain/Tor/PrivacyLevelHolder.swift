/// Where the privacy level is kept, as a backup restore sees it.
public protocol PrivacyLevelHolder: Sendable {
  var privacyLevel: PrivacyLevel { get }

  /// Whether a level is stored. Until one is, `privacyLevel` reads as `.maximum`.
  var isLevelChosen: Bool { get }

  /// Stores the first choice of a level, which `setLevel(_:)` does not for the level an unchosen
  /// holder already reads as.
  @discardableResult
  func chooseInitialLevel(_ new: PrivacyLevel) -> Bool

  /// Stores `new`, and applies it when it is a raise.
  @discardableResult
  func setLevel(_ new: PrivacyLevel) -> Bool
}
