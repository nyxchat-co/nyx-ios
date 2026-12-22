import Foundation
import NyxOnion
import os

/// The proof of work, scripted: it answers a fixed counter, notes what it was asked, and fails
/// when the test says so.
public final class FakePowSolver: PowSolver {
  public struct Solve: Equatable, Sendable {
    public let nonceLength: Int
    public let did: String
    public let bits: Int

    public init(nonceLength: Int, did: String, bits: Int) {
      self.nonceLength = nonceLength
      self.did = did
      self.bits = bits
    }
  }

  /// What `solve` throws when the test has set a failure.
  public struct Failure: Error {}

  /// The counter every solve answers.
  public static let counter: UInt64 = 4_242

  private let state = OSAllocatedUnfairLock(initialState: (solves: [Solve](), fails: false))

  public init() {}

  /// What the solver was asked, oldest first.
  public var solves: [Solve] { state.withLock { $0.solves } }

  /// From now on, every solve throws `Failure`.
  public func failing() { state.withLock { $0.fails = true } }

  public func solve(nonce: Data, did: String, bits: Int) async throws -> UInt64 {
    let fails = state.withLock { state in
      state.solves.append(Solve(nonceLength: nonce.count, did: did, bits: bits))
      return state.fails
    }
    if fails { throw Failure() }
    return Self.counter
  }
}
