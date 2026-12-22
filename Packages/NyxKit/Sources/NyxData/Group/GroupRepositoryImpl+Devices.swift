import Foundation
import NyxFoundation
import NyxNavia

/// The frames of a group that go to a member's linked devices as well (navia's
/// `docs/protocol.md`, 2.7).
extension GroupRepositoryImpl {
  /// Sends `envelope` from `ourGroupDid` to each linked device of `root`, right after its copy to
  /// `root` went, and returns whether every device has it. A device with no session yet starts
  /// from the spare it parked, and with none the copy does not ask it for one with an `init` that
  /// travels alone: the caller keeps the frame queued until the session exists. A copy that fails
  /// to pack or that the mediator refuses is dropped, as the device has the state from its sync
  /// and the root's copy is what decides whether the frame is still owed.
  @discardableResult
  func copyToDevices(_ envelope: String, from ourGroupDid: String, root: String) async throws
    -> Bool
  {
    var complete = true
    for device in try await devices.linkedOf(root) {
      do {
        let packed = try await NoDeviceInit.$active.withValue(true) {
          try await naviaManager.packRouted(envelope, from: ourGroupDid, to: device)
        }
        try await webSocketRepository.sendPaid(packed, with: payFunding)
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch is RatchetNoSessionError {
        complete = false
      } catch {
        log.warning("A group frame did not reach a linked device: \(type(of: error))")
      }
    }
    return complete
  }
}
