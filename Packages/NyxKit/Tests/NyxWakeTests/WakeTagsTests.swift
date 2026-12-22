import Foundation
import Testing

@testable import NyxWake

/// The tag vectors of `docs/protocols/mailboxes.md`, "The wake log", which the server's tests and
/// nyx-android's hold too.
struct WakeTagsTests {
  private let key = Data((0..<32).map(UInt8.init))

  private func hex(_ tag: UInt64) -> String { String(format: "%016llx", tag) }

  @Test(
    "the committed vectors",
    arguments: [
      (UInt32(20_000), 0, "ca21d37f1f75cc88"),
      (UInt32(20_000), 1, "be348b0e604b5fc6"),
      (UInt32(20_000), 47, "1c191f8371742299"),
      (UInt32(20_001), 0, "12c52da8695e9a0c"),
      (UInt32(0), 0, "4d3ad5aef16ca52f"),
    ])
  func vectors(day: UInt32, n: Int, expected: String) {
    #expect(hex(WakeTags.tag(key: key, day: day, n: n)) == expected)
  }

  @Test("tags is the 48 tags of the day in order")
  func tagsOfTheDay() {
    let tags = WakeTags.tags(of: key, day: 20_000)

    #expect(tags.count == 48)
    #expect(tags == (0..<48).map { WakeTags.tag(key: key, day: 20_000, n: $0) })
  }

  @Test("the slot id of the key is the committed vector, and the key resolves back from it")
  func slotId() {
    #expect(WakeTags.slotId(of: key) == "yNd2J2Clfx8")
    let other = Data((1...32).map(UInt8.init))
    #expect(WakeSlot.key(of: "yNd2J2Clfx8", among: [other, key]) == key)
    #expect(WakeSlot.key(of: "yNd2J2Clfx8", among: [other]) == nil)
  }
}
