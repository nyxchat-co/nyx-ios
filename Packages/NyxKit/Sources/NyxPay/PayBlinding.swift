import Foundation
import Navia

/// The blinding of one batch: the Navia library's `pay_blind_batch` and `pay_finalize_batch`
/// behind a port, so the issuing is tested without the native library.
protocol PayBlinding: Sendable {
  /// A request of `batch` fresh tokens for `epoch`, and the state that unblinds the answer.
  func blind(document: PayKeysDocument, epoch: String, now: Int64) throws -> (
    request: Data, state: Data
  )

  /// The tokens of `response`, in the order of the request.
  func finalize(state: Data, response: Data) throws -> [Data]
}

struct NaviaPayBlinding: PayBlinding {
  func blind(document: PayKeysDocument, epoch: String, now: Int64) throws -> (
    request: Data, state: Data
  ) {
    let blinded = try payBlindBatch(
      keysJson: document.json, directoryPublicKey: document.directoryKey,
      minVersion: document.keys.version, now: now, epoch: epoch, n: document.keys.batch)
    return (blinded.request, blinded.state)
  }

  func finalize(state: Data, response: Data) throws -> [Data] {
    try payFinalizeBatch(state: state, response: response)
  }
}
