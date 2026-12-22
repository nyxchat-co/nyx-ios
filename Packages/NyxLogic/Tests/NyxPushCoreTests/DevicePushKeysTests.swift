import CryptoKit
import Foundation
import NyxLogicTestSupport
import Testing

@testable import NyxPushCore

/// Pins how `DevicePushKeys` makes and drops the device push keys (`docs/protocols/push.md`,
/// "Registration"): a fresh 32-byte key per registration attempt, in the slot the registrar names,
/// and the deletion of both slots. Opening a wake under them is `WakePayloadTests`' and
/// `PushWakeHandlerTests`'.
struct DevicePushKeysTests {
  private let store = InMemoryPushKeyStore()

  @Test("should store a fresh 32-byte key in the slot it is asked for and hand it back")
  func creates() throws {
    let keys = DevicePushKeys(store: store)

    let key = try keys.create(in: .b)

    #expect(key.bitCount == 256)
    #expect(store.keys[.b] == key.withUnsafeBytes { Array($0) })
    #expect(store.keys[.a] == nil)
  }

  @Test("should make a new key for every attempt")
  func freshKeys() throws {
    let keys = DevicePushKeys(store: store)

    let first = try keys.create(in: .a).withUnsafeBytes { Array($0) }
    let second = try keys.create(in: .a).withUnsafeBytes { Array($0) }

    #expect(first != second)
    #expect(store.keys[.a] == second)
  }

  @Test("should hand back no key when the Keychain does not take it")
  func importFails() {
    store.makeImportsFail()

    #expect(throws: PushKeyKeychainError.self) {
      try DevicePushKeys(store: store).create(in: .a)
    }
    #expect(store.keys.isEmpty)
  }

  @Test("should delete both slots even when the first deletion fails")
  func deletesBoth() throws {
    store.importRaw([UInt8](repeating: 1, count: 32), at: .a)
    store.importRaw([UInt8](repeating: 2, count: 32), at: .b)
    store.makeDeletionFail(.a)

    #expect(throws: PushKeyKeychainError.self) {
      try DevicePushKeys(store: store).deleteAll()
    }
    #expect(store.deletions == [.a, .b])
    #expect(store.keys[.b] == nil)
  }

  @Test("should name the two slots as Android's aliases, each the other's other")
  func slots() {
    #expect(DevicePushKeySlot.a.alias == "nyx_device_push_key_a")
    #expect(DevicePushKeySlot.b.alias == "nyx_device_push_key_b")
    #expect(DevicePushKeySlot.a.other == .b)
    #expect(DevicePushKeySlot.b.other == .a)
    #expect(DevicePushKeySlot.fromWire("a") == .a)
    #expect(DevicePushKeySlot.fromWire("b") == .b)
    #expect(DevicePushKeySlot.fromWire("A") == nil)
    #expect(DevicePushKeySlot.fromWire(nil) == nil)
  }
}
