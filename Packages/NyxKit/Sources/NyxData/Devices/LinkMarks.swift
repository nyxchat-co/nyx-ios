import CryptoKit
import Foundation
import NyxDomain
import NyxSecurity

extension PendingLink {
  /// Tells the link of the device `id` again without giving away the id, or with it the key of the
  /// snapshot.
  static func mark(of id: String) -> String {
    SHA256.hash(data: Data("nyx-link-mark/v1\u{0}\(id)".utf8))
      .map { String(format: "%02x", $0) }.joined()
  }

  func isOf(_ id: String) -> Bool { deviceMark == Self.mark(of: id) }
}

/// `JoinMarker` in the preferences: an empty value is none.
public struct PreferenceJoinMarker: JoinMarker {
  private static let key = "join_pending"

  private let preferences: SecurePreferences

  public init(preferences: SecurePreferences) {
    self.preferences = preferences
  }

  public func stage() throws -> JoinStage? {
    try preferences.getString(Self.key).flatMap(JoinStage.init(rawValue:))
  }

  public func mark(_ stage: JoinStage) throws {
    try preferences.saveString(Self.key, stage.rawValue)
  }

  public func clear() throws {
    if try stage() != nil { try preferences.saveString(Self.key, "") }
  }

  public func finish() throws { try clear() }
}

/// `PendingLinkStore` in the preferences: an empty value is none.
public struct PreferencePendingLink: PendingLinkStore {
  private static let key = "link_pending"
  private static let maximum = "maximum"
  private static let sent = "sent"

  private let preferences: SecurePreferences

  public init(preferences: SecurePreferences) {
    self.preferences = preferences
  }

  public func get() throws -> PendingLink? {
    let parts = (try preferences.getString(Self.key) ?? "").split(separator: " ").map(String.init)
    guard let mark = parts.first else { return nil }
    return PendingLink(
      deviceMark: mark, atMaximum: parts.contains(Self.maximum), sent: parts.contains(Self.sent))
  }

  public func put(_ link: PendingLink) throws {
    let parts = [
      link.deviceMark, link.atMaximum ? Self.maximum : nil, link.sent ? Self.sent : nil,
    ]
    try preferences.saveString(Self.key, parts.compactMap { $0 }.joined(separator: " "))
  }

  public func clear() throws {
    if try get() != nil { try preferences.saveString(Self.key, "") }
  }
}
