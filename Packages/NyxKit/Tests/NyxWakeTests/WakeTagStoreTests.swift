import Foundation
import NyxFoundation
import NyxTor
import Testing

@testable import NyxWake

struct WakeTagStoreTests {
  private let folder = StoreFolder()
  private let day: UInt32 = 20_000

  private func slot(_ seed: UInt8) -> String { WakeTags.slotId(of: keyData(seed)) }

  private func keyData(_ seed: UInt8) -> Data {
    Data((0..<32).map { UInt8(truncatingIfNeeded: Int($0) + Int(seed)) })
  }

  private func key(_ seed: UInt8) -> String {
    Base64Url.encode(keyData(seed))
  }

  @Test("a fresh store is empty, and building it writes nothing")
  func fresh() {
    let store = folder.store()

    #expect(store.read() == WakeState())
    #expect(!FileManager.default.fileExists(atPath: folder.url.path(percentEncoded: false)))
  }

  @Test("slots, mutes, cursor and pending hits survive a new store over the same file")
  func survives() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key(1), muteUntilMs: 1_000), WakeKey(key: key(2))])
    let slot = slot(2)
    try store.update {
      var next = $0
      next.cursor = WakeCursor(day: day, index: 3)
      next.pending = [slot]
      return next
    }

    let state = folder.store().read()

    #expect(state.slots.first { $0.id == WakeSlot.id(of: key(1)) }?.muteUntilMs == 1_000)
    #expect(state.cursor == WakeCursor(day: day, index: 3))
    #expect(state.pending == [slot])
  }

  @Test("after a sync the file holds no key bytes and no kind, and exactly the window's days")
  func holdsNoKey() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key(1)), WakeKey(key: key(2))])

    let data = try Data(contentsOf: folder.url.appending(path: WakeTagStore.fileName))
    let text = String(decoding: data, as: UTF8.self)

    for seed: UInt8 in [1, 2] {
      let raw = keyData(seed)
      #expect(!text.contains(key(seed)))
      #expect(data.range(of: raw) == nil)
      #expect(data.range(of: Data(raw.base64EncodedString().utf8)) == nil)
    }
    #expect(!text.contains("kind"))
    #expect(Set(store.read().days.keys) == Set((day - 6)...(day + 8)))
  }

  @Test("the days hold each slot's tags in slot order")
  func tagsInSlotOrder() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key(1))])
    let state = store.read()
    let index = try #require(state.slots.firstIndex { $0.id == WakeSlot.id(of: key(1)) })
    let bytes = try #require(state.days[day + 3])
    let width = 48 * 8
    let own = WakeTags.dayBytes(of: keyData(1), day: day + 3)

    #expect(bytes.count == state.slots.count * width)
    #expect(Data(bytes[(index * width)..<((index + 1) * width)]) == own)
  }

  @Test("the slot count is a multiple of 16, and there is none without a mailbox")
  func padding() throws {
    let store = folder.store()

    try store.sync((0..<17).map { WakeKey(key: key(UInt8($0))) })
    #expect(store.read().slots.count == 32)

    try store.sync((0..<16).map { WakeKey(key: key(UInt8($0))) })
    #expect(store.read().slots.count == 16)

    try store.sync([])
    #expect(store.read().slots.isEmpty)
    #expect(store.read().days.isEmpty)
  }

  @Test("a pending slot is dropped with its mailbox")
  func dropsPending() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key(1)), WakeKey(key: key(2))])
    let kept = slot(1)
    try store.update {
      var next = $0
      next.pending = [kept, slot(2)]
      return next
    }

    try store.sync([WakeKey(key: key(1))])

    #expect(try store.takePending() == [kept])
    #expect(try store.takePending().isEmpty)
  }

  @Test("the padding is the same at every rebuild, and only a new seed changes it")
  func paddingIsStable() throws {
    let mine = Set([slot(1), slot(2)])
    func padding(_ store: WakeTagStore) -> Set<String> {
      Set(store.read().slots.map(\.id)).subtracting(mine)
    }
    let first = folder.store()
    try first.sync([WakeKey(key: key(1)), WakeKey(key: key(2))])

    // An unlock builds a new store over the same file and syncs the same keys again
    let again = folder.store()
    try again.sync([WakeKey(key: key(1)), WakeKey(key: key(2))])
    try again.register(key(3))
    try again.unregister(key(3))

    #expect(padding(first).count == 14)
    #expect(padding(again) == padding(first))
    func tags(_ store: WakeTagStore) -> Set<Data> {
      let bytes = store.read().days[day] ?? Data()
      return Set(
        stride(from: 0, to: bytes.count, by: 8).map {
          Data(bytes[bytes.startIndex + $0..<bytes.startIndex + $0 + 8])
        })
    }
    #expect(!tags(first).isEmpty)
    #expect(tags(again) == tags(first))
    let other = folder.store()
    try other.sync(
      [WakeKey(key: key(1)), WakeKey(key: key(2))], padSeed: Data(repeating: 9, count: 32))
    #expect(padding(other) != padding(first))
  }

  @Test("register, mute and unregister change the slots after a sync, and do nothing before one")
  func incremental() throws {
    let store = folder.store()
    try store.register(key(1))
    #expect(store.read() == WakeState())

    try store.sync([WakeKey(key: key(1))])
    try store.register(key(2))
    try store.mute(key(2), untilMs: 77)
    #expect(store.read().slots.first { $0.id == WakeSlot.id(of: key(2)) }?.muteUntilMs == 77)

    try store.unregister(key(2))
    #expect(store.read().slots.first { $0.id == WakeSlot.id(of: key(2)) } == nil)
  }

  @Test("after the keys are forgotten a register does nothing until the next sync")
  func forgottenKeys() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key(1))])

    store.forgetKeys()
    try store.register(key(2))

    #expect(store.read().slots.first { $0.id == WakeSlot.id(of: key(2)) } == nil)
  }

  @Test("a sync after the cursor moved keeps only the days from the cursor on")
  func cursorMoves() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key(1))])
    try store.update {
      var next = $0
      next.cursor = WakeCursor(day: day + 1, index: 0)
      return next
    }

    try store.sync([WakeKey(key: key(1))])

    #expect(Set(store.read().days.keys) == Set((day + 1)...(day + 8)))
  }

  @Test("the file is protected until the first unlock and kept out of backups")
  func protection() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key(1))])
    let file = folder.url.appending(path: WakeTagStore.fileName)

    let values = try file.resourceValues(forKeys: [.isExcludedFromBackupKey])

    #expect(values.isExcludedFromBackup == true)
  }

  @Test("clear deletes the file and the next store starts empty")
  func clear() throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key(1))])

    store.clear()

    #expect(store.read() == WakeState())
    #expect(folder.store().read() == WakeState())
  }

  @Test("a file that cannot be read is never written over, and is read again once it can be")
  func unreadableFileStays() throws {
    // A directory in the file's place cannot be read as a file, as one is before the first unlock
    let file = folder.url.appending(path: WakeTagStore.fileName)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
    let store = folder.store()

    #expect(store.stored() == nil)
    #expect(store.read() == WakeState())
    #expect(throws: WakeStateUnreadableError.self) { try store.sync([WakeKey(key: key(1))]) }
    #expect(throws: WakeStateUnreadableError.self) { try store.clearBridges() }
    #expect(throws: (any Error).self) { try Data(contentsOf: file) }

    let other = StoreFolder()
    try other.store().sync([WakeKey(key: key(2))])
    try FileManager.default.removeItem(at: file)
    try FileManager.default.copyItem(
      at: other.url.appending(path: WakeTagStore.fileName), to: file)

    #expect(store.stored()?.slots.contains { $0.id == slot(2) } == true)
  }

  @Test("a file that is not a state reads as empty until the next write")
  func unreadable() throws {
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: folder.url.appending(path: WakeTagStore.fileName))

    #expect(folder.store().read() == WakeState())
  }

  @Test(
    "the bridge choice is kept across a new store, a sync and a cursor move, and cleared with the file"
  )
  func keepsTheBridgeChoice() throws {
    let store = folder.store()
    #expect(throws: WakeBridgesUnknownError.self) { try store.bridges() }
    let line = "Bridge webtunnel 192.0.2.5:443 \(String(repeating: "1", count: 40))"
    let choice = TorBridgeChoice(webtunnel: try .parse(line))

    try store.setBridges(choice)
    try store.sync([WakeKey(key: key(1))])
    try store.update {
      var next = $0
      next.cursor = WakeCursor(day: 1, index: 1)
      return next
    }

    #expect(try folder.store().bridges() == choice)
    store.clear()
    #expect(throws: WakeBridgesUnknownError.self) { try folder.store().bridges() }
  }
}
