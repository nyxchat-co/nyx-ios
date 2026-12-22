import NyxDomain
import Observation

/// The "Screen security" switch as the scene sees it: the privacy cover follows it, and a change
/// in Settings applies at once, without a restart.
@MainActor
@Observable
public final class ScreenSecurityModel {
  /// The stored choice.
  public private(set) var isEnabled: Bool

  @ObservationIgnored private let store: ScreenSecurityStore

  public init(store: ScreenSecurityStore) {
    self.store = store
    isEnabled = store.isEnabled
  }

  /// Follows the stored choice until the caller's task is cancelled.
  public func observe() async {
    for await stored in store.observe() {
      isEnabled = stored
    }
  }
}
