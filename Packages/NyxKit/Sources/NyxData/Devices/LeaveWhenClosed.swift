import Foundation
import NyxDomain
import NyxFoundation

/// Wipes a linked device that was removed while it was away (nyx-android's `LeaveWhenClosed`). Only
/// the main device of the account was ever given the closing of a DID of ours, so one that verifies
/// for the very DID this device has just authenticated as says that it was removed. Anything else is
/// an ordinary failed AUTH. The accounts are closed already, so nothing is asked of the mediator.
public actor LeaveWhenClosed: ClosedRefusal {
  private let closer: any Closer
  private let erase: @Sendable () async throws -> Void
  /// One wipe, however many links are refused meanwhile.
  private var leaving = false
  private let log = NyxLog(.chat)

  public init(closer: any Closer, erase: @escaping @Sendable () async throws -> Void) {
    self.closer = closer
    self.erase = erase
  }

  public func take(did: String, closing: Data) async {
    let owner: String?
    do {
      owner = try await closer.owner(of: closing)
    } catch {
      // Navia closed under a lock: the next refusal is read again
      log.debug("A closing was not read: \(errorTypeName(error))")
      return
    }
    guard let owner, owner.utf8.elementsEqual(did.utf8), !leaving else { return }
    leaving = true
    // The process outlives the wipe, and the phone may be linked and removed again; one that
    // failed is tried at the next refusal
    defer { leaving = false }
    do {
      try await erase()
    } catch {
      log.warning("A removed device was not erased: \(errorTypeName(error))")
    }
  }
}
