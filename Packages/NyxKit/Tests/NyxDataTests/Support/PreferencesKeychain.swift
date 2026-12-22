import Foundation
import NyxSecurity
import Security
import os

/// A `KeychainStoring` in memory under `SecurePreferences`, which records every value the
/// preferences write, in order, and can be told to refuse writes: what the Mockito mock of
/// Android's `UserPreferences` records and stubs, with the real preferences on top.
///
/// `SecurePreferences` writes its whole item, the JSON object of every key, on each change, so a
/// write is recorded as the keys whose values it changed or added.
final class PreferencesKeychain: KeychainStoring {
  /// One write of the item: the keys it changed or added, and the values after it.
  struct Write: Sendable {
    let changedKeys: [String]
    let values: [String: PreferenceValue]
  }

  /// A value of the item, decoded from its JSON.
  enum PreferenceValue: Sendable, Hashable {
    case bool(Bool)
    case integer(Int64)
    case string(String)
  }

  private struct State: Sendable {
    var items: [String: Data] = [:]
    var writes: [Write] = []
    var refusedWrites: [Write] = []
    var reads = 0
    var refuseWrite: (@Sendable (Write) -> Bool)?
    var refuseEverything = false
  }

  /// The status a refused call throws.
  static let refusal = KeychainError(status: errSecInteractionNotAllowed)

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// Every write so far, oldest first; a refused write is not recorded.
  var writes: [Write] { state.withLock { $0.writes } }

  /// Every write refused by `refuseWrites(where:)`, oldest first.
  var refusedWrites: [Write] { state.withLock { $0.refusedWrites } }

  /// The keys each write changed, oldest first, each write's keys sorted.
  var changedKeys: [[String]] { writes.map(\.changedKeys) }

  /// How many reads were made.
  var reads: Int { state.withLock { $0.reads } }

  /// The items, by account.
  var items: [String: Data] { state.withLock { $0.items } }

  /// The values the preferences' item holds now.
  var values: [String: PreferenceValue] {
    state.withLock { state in
      state.items[SecurePreferences.account].map(Self.decode) ?? [:]
    }
  }

  /// Makes every later write that `refuse` holds for throw `refusal`, storing nothing.
  func refuseWrites(where refuse: @escaping @Sendable (Write) -> Bool) {
    state.withLock { $0.refuseWrite = refuse }
  }

  /// Makes every later call throw `refusal`, or succeed again for false.
  func refuseEverything(_ refuse: Bool) {
    state.withLock { $0.refuseEverything = refuse }
  }

  func read(account: String) throws -> Data? {
    try state.withLock { state in
      if state.refuseEverything { throw Self.refusal }
      state.reads += 1
      return state.items[account]
    }
  }

  func add(_ value: Data, account: String) throws -> Bool {
    try state.withLock { state in
      guard state.items[account] == nil else { return false }
      try Self.record(value, account: account, in: &state)
      return true
    }
  }

  func write(_ value: Data, account: String) throws {
    try state.withLock { state in try Self.record(value, account: account, in: &state) }
  }

  func delete(account: String) throws {
    try state.withLock { state in
      if state.refuseEverything { throw Self.refusal }
      state.items[account] = nil
    }
  }

  func deleteAll() throws {
    try state.withLock { state in
      if state.refuseEverything { throw Self.refusal }
      state.items.removeAll()
    }
  }

  private static func record(_ value: Data, account: String, in state: inout State) throws {
    if state.refuseEverything { throw refusal }
    let before = state.items[account].map(decode) ?? [:]
    let after = decode(value)
    let write = Write(
      changedKeys: after.keys.filter { before[$0] != after[$0] }.sorted(), values: after)
    if let refuse = state.refuseWrite, refuse(write) {
      state.refusedWrites.append(write)
      throw refusal
    }
    state.items[account] = value
    state.writes.append(write)
  }

  /// The keys and values of the JSON object `data` holds.
  private static func decode(_ data: Data) -> [String: PreferenceValue] {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return [:]
    }
    var values: [String: PreferenceValue] = [:]
    for (key, value) in object {
      if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
        values[key] = .bool(number.boolValue)
      } else if let number = value as? NSNumber {
        values[key] = .integer(number.int64Value)
      } else if let text = value as? String {
        values[key] = .string(text)
      }
    }
    return values
  }
}
