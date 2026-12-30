import Foundation
import Security

/// A value of an encrypted preferences file, as Android's `SharedPreferences` types them. An
/// Android `Int` and `Long` are both an `integer` here.
enum PreferenceValue: Codable, Sendable, Hashable {
  case bool(Bool)
  case integer(Int64)
  case string(String)

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Int64.self) {
      self = .integer(value)
    } else {
      self = .string(try container.decode(String.self))
    }
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .bool(let value): try container.encode(value)
    case .integer(let value): try container.encode(value)
    case .string(let value): try container.encode(value)
    }
  }

  var bool: Bool? {
    if case .bool(let value) = self { value } else { nil }
  }

  var integer: Int64? {
    if case .integer(let value) = self { value } else { nil }
  }

  var string: String? {
    if case .string(let value) = self { value } else { nil }
  }
}

/// One of Android's EncryptedSharedPreferences files as one Keychain item: a JSON object of every
/// key and its value, under `account`.
///
/// The item is the one copy every instance shares, as `Context.getSharedPreferences` hands every
/// caller in the process the one file: each read and each change starts from the item as stored,
/// so a read sees what another instance wrote, and a change never writes back a value another
/// instance has since changed or removed. One lock, held by every instance, covers each change from
/// its read to its write, so concurrent changes are applied one after the other and none is lost.
///
/// The values last read or written are kept in memory too, and a read answers with them when the
/// Keychain refuses, as it does while the device is locked, as `SharedPreferences` answers from the
/// file it keeps in memory. A change never starts from them: it throws then. Each change is written
/// to the Keychain before it shows in memory, and a failed write changes neither.
final class KeychainPreferenceFile: @unchecked Sendable {
  /// Held across every read and every change of every instance, so two instances over one item
  /// take turns as well.
  private static let lock = NSLock()

  private let keychain: any KeychainStoring
  private let account: String
  // Guarded by `lock`: the values last read or written.
  private var cached: [String: PreferenceValue]?

  init(keychain: any KeychainStoring, account: String) {
    self.keychain = keychain
    self.account = account
  }

  /// The value under `key`, or nil when there is none.
  ///
  /// - Throws: `KeychainError` when the item cannot be read, before any value is in memory, or
  ///   cannot be decoded; never nil in place of a value the Keychain would not hand over.
  func value(_ key: String) throws -> PreferenceValue? {
    try values()[key]
  }

  /// Every key and its value, read from the Keychain, or the values in memory when the Keychain
  /// refuses the read.
  ///
  /// - Throws: `KeychainError` when the item cannot be read, before any value is in memory, or
  ///   cannot be decoded.
  func values() throws -> [String: PreferenceValue] {
    try Self.lock.withLock {
      let data: Data?
      do {
        data = try keychain.read(account: account)
      } catch {
        guard let cached else { throw error }
        return cached
      }
      let values = try Self.decode(data)
      cached = values
      return values
    }
  }

  /// Applies `change` to the values as stored and writes the result.
  ///
  /// - Throws: `KeychainError` when the item cannot be read, decoded or written; nothing changes
  ///   then.
  func edit(_ change: (inout [String: PreferenceValue]) -> Void) throws {
    try Self.lock.withLock {
      var values = try Self.decode(keychain.read(account: account))
      change(&values)
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      let data: Data
      do {
        data = try encoder.encode(values)
      } catch {
        throw KeychainError(status: errSecParam)
      }
      try keychain.write(data, account: account)
      cached = values
    }
  }

  /// Removes every value, and the item.
  ///
  /// - Throws: `KeychainError` when the Keychain refuses the removal; nothing changes then.
  func clear() throws {
    try Self.lock.withLock {
      try keychain.delete(account: account)
      cached = [:]
    }
  }

  /// Drops the values in memory, for an item that was removed by another way than `clear()`.
  func forgetCached() {
    Self.lock.withLock { cached = nil }
  }

  /// The values `data` holds: none when there is no item.
  private static func decode(_ data: Data?) throws -> [String: PreferenceValue] {
    guard let data else { return [:] }
    do {
      return try JSONDecoder().decode([String: PreferenceValue].self, from: data)
    } catch {
      throw KeychainError(status: errSecDecode)
    }
  }
}
