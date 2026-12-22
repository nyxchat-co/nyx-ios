import CryptoKit
import NyxDomain
import NyxPushCore
import NyxTestSupport
import Testing

@testable import NyxAppCore

/// What the install reset and the device wipe both erase of the push: the device push keys and the
/// push state (`AppPlatform.erasePushKeysAndState()`). nyx-android's `AndroidPushKeystore` and its
/// preferences go with the app on a reinstall; the iOS Keychain keeps the keys.
@MainActor
@Suite
struct PushEraseTests {
  private func seeded() throws -> (platform: AppPlatform, keys: InMemoryPushKeyStore) {
    let platform = try ContainerHarness().platform
    let keys = try #require(platform.pushKeyStore as? InMemoryPushKeyStore)
    for slot in DevicePushKeySlot.allCases {
      keys.importRaw([UInt8](repeating: 7, count: 32), at: slot)
    }
    _ = try platform.pushStateStore.update { state in
      var next = state
      next.token = "abcd"
      return next
    }
    return (platform, keys)
  }

  @Test("should delete both device push keys and the push state")
  func erasesKeysAndState() throws {
    let (platform, keys) = try seeded()
    #expect(!keys.keys.isEmpty)
    #expect(platform.pushStateStore.read().token == "abcd")

    try platform.erasePushKeysAndState()

    #expect(keys.keys.isEmpty)
    #expect(platform.pushStateStore.read().token == nil)
  }

  @Test("should try every deletion and throw the first failure")
  func triesEverythingAndThrows() throws {
    let (platform, keys) = try seeded()
    let first = try #require(DevicePushKeySlot.allCases.first)
    keys.makeDeletionFail(first)

    #expect(throws: (any Error).self) { try platform.erasePushKeysAndState() }

    #expect(keys.keys.count == DevicePushKeySlot.allCases.count - 1)
    #expect(platform.pushStateStore.read().token == nil)
  }

  @Test("should erase nothing and not throw on a phone with no push keys or state")
  func eraseOfNothing() throws {
    let platform = try ContainerHarness().platform

    try platform.erasePushKeysAndState()
  }
}
