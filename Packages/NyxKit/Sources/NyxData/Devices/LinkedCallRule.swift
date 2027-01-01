import Foundation
import NyxDomain
import NyxPersistence

/// Whether this device may take part in a call from a DID it speaks as (`docs/protocols/calls.md`).
/// At Maximum, by its own level or the one the main device told, a linked device does only from a
/// mailbox of its own: a call goes with the chat's ring token, which the main device uses from that
/// chat's mailbox, and from any other DID that token ties the mailbox to the account. A DID or a
/// level that cannot be told is none. The main device takes part from any.
public struct LinkedCallRule: Sendable {
  private let directory: DeviceDirectory
  private let store: DeviceStore
  private let isMaximum: @Sendable () -> Bool
  private let isMailbox: @Sendable (String) async throws -> Bool

  /// `isMaximum` is this device's own level, and true while that is a guess.
  public init(
    directory: DeviceDirectory, store: DeviceStore, isMaximum: @escaping @Sendable () -> Bool,
    isMailbox: @escaping @Sendable (String) async throws -> Bool
  ) {
    self.directory = directory
    self.store = store
    self.isMaximum = isMaximum
    self.isMailbox = isMailbox
  }

  public func allows(_ wireDid: String) async -> Bool {
    do {
      if try await directory.isMain() { return true }
      if !isMaximum(),
        try await store.mainLevel() != PrivacyLevel.allCases.firstIndex(of: .maximum)
      {
        return true
      }
      return try await isMailbox(wireDid)
    } catch {
      return false
    }
  }
}
