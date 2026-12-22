import Foundation
import Testing

@testable import NyxData

/// The free space the Low space banner and the Storage screen read: what the file system says now,
/// never a value a `URL` kept from an earlier read.
@Suite
struct DataPartitionSpaceTests {
  @Test("the free space is read from the file system, not from the values a URL cached")
  func freeSpaceIgnoresCachedResourceValues() {
    var volume = URL.homeDirectory
    volume.setTemporaryResourceValue(
      Int64(1), forKey: .volumeAvailableCapacityForImportantUsageKey)
    volume.setTemporaryResourceValue(Int(1), forKey: .volumeTotalCapacityKey)
    let space = DataPartitionSpace(volume: volume)

    #expect(space.freeBytes() > 1)
    #expect(space.totalBytes() > 1)
  }

  @Test("a volume that can be read gives a free space within its total")
  func freeSpaceIsWithinTheTotal() {
    let space = DataPartitionSpace()

    #expect(space.freeBytes() > 0)
    #expect(space.freeBytes() <= space.totalBytes())
  }
}
