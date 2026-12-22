import Foundation
import NyxDomain

/// Whether the issuer said the subscription has ended (`not_entitled`), kept in the encrypted
/// preferences so the banner of the paywall lane survives a restart. Nothing is deleted when it is
/// set: the marks already placed last to the end of their month.
public final class PayLapse: Sendable {
  static let key = "pay_lapsed"

  private let preferences: any AutoDownloadPreferences

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
  }

  /// Whether the last answer of the issuer was `not_entitled`.
  public var isLapsed: Bool {
    (try? preferences.getString(Self.key)) == "1"
  }

  func set(_ lapsed: Bool) {
    guard lapsed != isLapsed else { return }
    try? preferences.putString(Self.key, lapsed ? "1" : "0")
  }
}
