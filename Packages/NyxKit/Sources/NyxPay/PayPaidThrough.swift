import Foundation
import NyxDomain

/// What the issuer last said of the plan, kept in the encrypted preferences: the first day each
/// credential kind no longer covers, and the months it would sign no more of. It is shown in the
/// Subscription section and gates no feature.
public final class PayPaidThrough: Sendable {
  private let preferences: any AutoDownloadPreferences

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
  }

  /// The day ("YYYY-MM-DD") held for `kind`.
  func day(kind: String) -> String? {
    // A build before lifetime codes may have kept the lifetime day as a date; it is no date
    guard let held = try? preferences.getString(Self.key(kind)),
      held != SubscriptionDates.lifetimeDay
    else { return nil }
    return held
  }

  /// Keeps `day` when it is later than the one held.
  func keep(_ day: String, kind: String) {
    if let held = self.day(kind: kind), held >= day { return }
    try? preferences.putString(Self.key(kind), day)
  }

  /// The hash of the code that said it never ends; nil when none does. A date would outlive a
  /// revocation, so the code itself is remembered.
  func lifetimeOwner() -> String? {
    guard let owner = try? preferences.getString(Self.lifetimeKey), !owner.isEmpty else {
      return nil
    }
    return owner
  }

  func setLifetimeOwner(_ credential: PayCredential) {
    try? preferences.putString(Self.lifetimeKey, FamilySlots.hashHex(credential.value))
  }

  /// Forgets the lifetime when `credential` is the code that said it.
  func forgetLifetime(ifOwner credential: PayCredential) {
    guard lifetimeOwner() == FamilySlots.hashHex(credential.value) else { return }
    try? preferences.putString(Self.lifetimeKey, "")
  }

  /// Whether the issuer had given its share of batches for `epoch` and would sign no more.
  func isUsedUp(_ epoch: String) -> Bool {
    (try? preferences.getString(Self.usedUpKey(epoch))) == "1"
  }

  func setUsedUp(_ usedUp: Bool, epoch: String) {
    guard usedUp != isUsedUp(epoch) else { return }
    try? preferences.putString(Self.usedUpKey(epoch), usedUp ? "1" : "")
  }

  private static let lifetimeKey = "pay_lifetime_owner"

  private static func usedUpKey(_ epoch: String) -> String { "pay_used_up_" + epoch }

  private static func key(_ kind: String) -> String { "pay_paid_through_" + kind }
}
