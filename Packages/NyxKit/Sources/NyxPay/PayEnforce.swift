import Foundation
import NyxDomain

/// Whether the mediator refuses unmarked forwards (`pay.enforce` of the last session), kept in the
/// encrypted preferences; unknown counts as enforced, as production enforces. It only decides
/// whether the paywall, the banner and the section in Settings show; the mediator's mark alone
/// gates sending.
public final class PayEnforce: Sendable {
  static let key = "pay_enforce"

  private let preferences: any AutoDownloadPreferences

  public init(preferences: any AutoDownloadPreferences) {
    self.preferences = preferences
  }

  public var isEnforced: Bool {
    (try? preferences.getString(Self.key)) != "0"
  }

  func set(_ enforced: Bool) {
    guard enforced != isEnforced else { return }
    try? preferences.putString(Self.key, enforced ? "1" : "0")
  }
}
