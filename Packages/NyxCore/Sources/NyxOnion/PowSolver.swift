import Foundation

/// The proof of work of an AUTH on the mediator's onion listener (`docs/protocols/whistles.md`,
/// "Transport: one socket over Tor per whistle"): the smallest counter `n` for which
/// `SHA-256("nyx-pow-1" || nonce || did || n_le64)` has at least `bits` leading zero bits. The one
/// implementation, `UniffiPowSolver` of NyxTor, runs navia-tor's solver, so the rest of the app,
/// and its tests, never load the library.
public protocol PowSolver: Sendable {
  /// The counter for `nonce` (the 16 raw bytes of the hello's challenge) and `did` at `bits`.
  /// Cancelling the caller stops the search.
  ///
  /// - Throws: an error when the arguments are refused, the search is cancelled natively or fails
  ///   to start.
  func solve(nonce: Data, did: String, bits: Int) async throws -> UInt64
}
