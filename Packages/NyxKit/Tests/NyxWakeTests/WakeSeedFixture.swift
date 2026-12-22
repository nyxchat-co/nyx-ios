import Foundation

@testable import NyxWake

extension WakeTagStore {
  /// The padding seed the tests of the wake store sync with.
  static let testPadSeed = Data((0..<32).map { UInt8(truncatingIfNeeded: $0 * 7 + 1) })

  func sync(_ keys: [WakeKey]) throws { try sync(keys, padSeed: Self.testPadSeed) }
}
