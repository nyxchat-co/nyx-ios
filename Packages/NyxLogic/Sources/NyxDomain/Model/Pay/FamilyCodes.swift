/// What came of a change to the codes of a family plan.
public enum SlotsResult: Sendable, Equatable {
  /// The issuer took the set; these are the codes now.
  case done([String])
  /// This account holds no family purchase.
  case noFamilyPurchase
  /// The plan's codes are all made.
  case full
  /// The issuer may hold codes made on another phone or before a reinstall, and adding one cancels
  /// them: ask first.
  case unconfirmed
  /// The issuer refused the set: the codes held here are not the ones it knows.
  case rejected
  case failed
}

public enum FamilyPlan {
  /// People besides the payer.
  public static let maxCodes = 4
}

/// The codes the payer of a family plan makes and hands to the people of the plan.
public protocol FamilyCodesService: Sendable {
  /// The codes kept on this device.
  func list() async -> [String]
  /// Whether a change here cancels no code but the ones it means to, as far as this phone can tell.
  func knowsAll() async -> Bool
  /// Without `confirmed`, an add that may cancel codes this device does not know sends nothing and
  /// answers `.unconfirmed`.
  func add(confirmed: Bool) async -> SlotsResult
  func remove(_ code: String) async -> SlotsResult
  /// Tells the issuer the plan has no codes, then forgets the ones held here. Everyone who redeemed
  /// one loses access.
  func reset() async -> SlotsResult
}
