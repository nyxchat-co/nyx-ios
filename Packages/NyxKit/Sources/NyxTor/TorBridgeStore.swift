import Foundation
import NyxDomain
import NyxFoundation

/// The bridge choice in the encrypted preferences the other per-person settings use, as one
/// entry: the webtunnel bridge lines, when there are any. Derived from nyx-android's
/// `TorBridgeStore`.
///
/// An entry this build cannot read (lines that no longer parse) throws, like a preferences file
/// that cannot be read: a caller that starts Tor does not start it straight to the network on a
/// choice it never saw. Nothing stored is the default choice: direct first, Snowflake when blocked.
public struct TorBridgeStore: Sendable {
  static let key = "tor_bridge"

  private struct Entry: Codable {
    let lines: [String]?
  }

  private let preferences: any AutoDownloadPreferences
  private let copy: (@Sendable (TorBridgeChoice) throws -> Void)?
  private let clearCopy: (@Sendable () -> Void)?
  private let log = NyxLog(.tor)

  /// With `copy`, every saved choice is handed on as well: the closed app cannot read the
  /// preferences before the first unlock after a start, so it keeps a copy of its own.
  public init(
    preferences: any AutoDownloadPreferences,
    copy: (@Sendable (TorBridgeChoice) throws -> Void)? = nil,
    clearCopy: (@Sendable () -> Void)? = nil
  ) {
    self.preferences = preferences
    self.copy = copy
    self.clearCopy = clearCopy
  }

  /// Hands the saved choice to `copy` again, for a copy that may be older than the choice.
  ///
  /// - Throws: what `current()` or `copy` throws.
  public func mirror() throws {
    try copy?(try current())
  }

  /// The saved choice.
  ///
  /// - Throws: what the preferences throw when they cannot be read, and
  ///   `UnreadableBridgeChoiceError` for an entry that cannot be read.
  public func current() throws -> TorBridgeChoice {
    guard let stored = try preferences.getString(Self.key) else { return TorBridgeChoice() }
    guard let entry = try? JSONDecoder().decode(Entry.self, from: Data(stored.utf8)) else {
      log.warning("The saved bridge choice cannot be read")
      throw UnreadableBridgeChoiceError()
    }
    guard let lines = entry.lines else { return TorBridgeChoice() }
    guard let bridges = try? TorBridgeSetting.Webtunnel.parse(lines.joined(separator: "\n")) else {
      log.warning("The saved bridge lines no longer parse")
      throw UnreadableBridgeChoiceError()
    }
    return TorBridgeChoice(webtunnel: bridges)
  }

  /// Saves `choice`.
  ///
  /// - Throws: what the copy or the preferences throw when a write is refused; the saved choice
  ///   stays as it was then.
  public func save(_ choice: TorBridgeChoice) throws {
    let entry = Entry(lines: choice.webtunnel?.lines)
    let stored = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
    // The copy goes first: if it fails the closed app must not keep the old choice, so it is
    // cleared and the pass refuses to start Tor until a session open mirrors the choice again
    do {
      try copy?(choice)
    } catch {
      clearCopy?()
      throw error
    }
    let previous = try? current()
    do {
      try preferences.putString(Self.key, stored)
    } catch {
      // The copy must not keep a choice that was not saved
      if let previous { try? copy?(previous) } else { clearCopy?() }
      throw error
    }
  }
}

/// The saved bridge choice is not one this build can read.
public struct UnreadableBridgeChoiceError: Error, Sendable, Equatable {}
