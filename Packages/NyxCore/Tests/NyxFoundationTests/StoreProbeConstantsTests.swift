import Foundation
import Testing

@testable import NyxFoundation

/// The port of nyx-android's `StoreProbeConstantsTest`.
///
/// Navia's `validate_storage_category` and `validate_storage_key` accept `[A-Za-z0-9_-]`, a
/// category of at most 64 characters and a key of at most 255. A probe name outside that rule
/// would make every probe read fail with a validation error, which reads as a store that is down,
/// so no frame would ever reach the unpack cap and the failure would show only as a warning in the
/// log.
struct StoreProbeConstantsTests {
  private func isStorageName(_ text: String) -> Bool {
    text.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil
  }

  @Test("should keep the store probe category within navia's storage name rule")
  func storeProbeCategory() {
    let category = AppConstants.WebSocket.storeProbeCategory
    #expect(isStorageName(category))
    #expect((1...64).contains(category.count))
  }

  @Test("should keep the store probe key within navia's storage name rule")
  func storeProbeKey() {
    let key = AppConstants.WebSocket.storeProbeKey
    #expect(isStorageName(key))
    #expect((1...255).contains(key.count))
  }
}
