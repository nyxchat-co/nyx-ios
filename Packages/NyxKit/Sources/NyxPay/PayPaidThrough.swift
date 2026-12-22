import Foundation
import NyxDomain

/// The first day each credential kind no longer covers, as the issuer last said, kept in the
/// encrypted preferences. It is shown in the Subscription section and decides nothing.
public final class PayPaidThrough: Sendable {
  private let preferences: any AutoDownloadPreferences

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
  }

  /// The day ("YYYY-MM-DD") held for `kind`.
  func day(kind: String) -> String? {
    try? preferences.getString(Self.key(kind))
  }

  /// Keeps `day` when it is later than the one held.
  func keep(_ day: String, kind: String) {
    if let held = self.day(kind: kind), held >= day { return }
    try? preferences.putString(Self.key(kind), day)
  }

  private static func key(_ kind: String) -> String { "pay_paid_through_" + kind }
}
