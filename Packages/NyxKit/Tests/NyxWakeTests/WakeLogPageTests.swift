import Foundation
import Testing

@testable import NyxWake

struct WakeLogPageTests {
  private func bytes(day: UInt32, first: UInt32, tags: [UInt64], reserved: UInt32 = 0) -> Data {
    var data = Data()
    for word in [day, first, UInt32(tags.count), reserved] {
      withUnsafeBytes(of: word.bigEndian) { data.append(contentsOf: $0) }
    }
    for tag in tags { withUnsafeBytes(of: tag.bigEndian) { data.append(contentsOf: $0) } }
    return data
  }

  @Test("a page reads its day, its first index and its tags")
  func reads() throws {
    let page = try #require(
      WakeLogPage(bytes: bytes(day: 20_000, first: 5, tags: [1, UInt64.max, 7])))

    #expect(page.day == 20_000)
    #expect(page.firstIndex == 5)
    #expect(page.endIndex == 8)
    #expect(page.entries == [1, UInt64.max, 7])
  }

  @Test("an empty page is a page")
  func empty() throws {
    #expect(try #require(WakeLogPage(bytes: bytes(day: 7, first: 0, tags: []))).entries.isEmpty)
  }

  @Test(
    "a short header, a reserved word that is not zero and a count that does not fit are no page")
  func refused() {
    #expect(WakeLogPage(bytes: Data(count: 15)) == nil)
    #expect(WakeLogPage(bytes: bytes(day: 1, first: 0, tags: [1], reserved: 1)) == nil)
    #expect(WakeLogPage(bytes: bytes(day: 1, first: 0, tags: [1, 2]).prefix(24)) == nil)
    #expect(WakeLogPage(bytes: bytes(day: 1, first: 0, tags: [1]) + Data([0])) == nil)
  }
}
