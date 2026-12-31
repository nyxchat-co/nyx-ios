import Foundation
import Testing

@testable import NyxPersistence

/// `DeviceStore`: a signed list is applied only when it is newer and clean, a device a list drops
/// is retired for good, and a spare is used up once.
@Suite(.timeLimit(.minutes(1)))
struct DeviceStoreTests {
  private static let root = "did:peer:2.root"
  private static let phone = "did:peer:2.phone"
  private static let laptop = "did:peer:2.laptop"
  private static let ik = Data(repeating: 4, count: 32)

  private let directory: TestDirectory
  private let store: DeviceStore

  init() throws {
    directory = try TestDirectory()
    store = DeviceStore(database: try openDatabase(in: directory))
  }

  private func list(_ version: Int64, root: String = DeviceStoreTests.root) -> DeviceListRecord {
    DeviceListRecord(
      rootDid: root, own: false, version: version, tag: "tag-\(version)", blob: Data([1]))
  }

  private func device(_ did: String, root: String = DeviceStoreTests.root) -> DeviceRecord {
    DeviceRecord(rootDid: root, deviceDid: did, ik: Self.ik)
  }

  @Test("a list with a higher version adds its devices, an equal or lower one changes nothing")
  func appliesOnlyAHigherVersion() async throws {
    let first = try await store.apply(list(5), devices: [device(Self.phone)], now: 10)
    let same = try await store.apply(list(5), devices: [device(Self.laptop)], now: 11)
    let lower = try await store.apply(list(4), devices: [], now: 12)

    #expect(first == .applied(removed: []))
    #expect(same == .notNewer)
    #expect(lower == .notNewer)
    #expect(try await store.devices(root: Self.root).map(\.deviceDid) == [Self.phone])
    #expect(try await store.list(root: Self.root)?.version == 5)
  }

  @Test("a device the next list leaves out is retired, and no later list brings it back")
  func retiresARemovedDevice() async throws {
    _ = try await store.apply(list(1), devices: [device(Self.phone), device(Self.laptop)], now: 10)

    let removal = try await store.apply(list(2), devices: [device(Self.laptop)], now: 20)
    let back = try await store.apply(
      list(3), devices: [device(Self.phone), device(Self.laptop)], now: 30)

    #expect(removal == .applied(removed: [Self.phone]))
    #expect(back == .refused)
    #expect(try await store.device(Self.phone)?.retiredAt == 20)
    #expect(try await store.devices(root: Self.root).map(\.deviceDid) == [Self.laptop])
    #expect(try await store.list(root: Self.root)?.version == 2)
  }

  @Test("a device that another root's list names is refused")
  func refusesAnotherRootsDevice() async throws {
    _ = try await store.apply(list(1), devices: [device(Self.phone)], now: 10)

    let stolen = try await store.apply(
      list(1, root: "did:peer:2.other"), devices: [device(Self.phone, root: "did:peer:2.other")],
      now: 11)

    #expect(stolen == .refused)
    #expect(try await store.list(root: "did:peer:2.other") == nil)
  }

  @Test("a spare is used up once")
  func aSpareIsUsedUpOnce() async throws {
    try await store.putSpareOut(
      SpareOutRecord(ourDid: "did:peer:2.me", peerDid: Self.root, otk: "o", parkedAt: 1))

    let first = try await store.consumeSpareOut(ourDid: "did:peer:2.me", peerDid: Self.root, now: 5)
    let again = try await store.consumeSpareOut(ourDid: "did:peer:2.me", peerDid: Self.root, now: 6)

    #expect(first)
    #expect(!again)
    #expect(
      try await store.spareOut(ourDid: "did:peer:2.me", peerDid: Self.root)?.consumedAt == 5)
  }
}

/// The level of the main device on a linked device: what it told, and what was raised here.
@Suite(.timeLimit(.minutes(1)))
struct MainDeviceLevelTests {
  private typealias Said = (level: Int, rev: Int64)

  @Test("a raise made here lifts the held level until the main device tells a newer one")
  func raisedAndTold() async throws {
    let (standard, tor, max) = (0, 1, 2)
    let table: [(name: String, told: Said?, raised: Said, later: Said?, held: Int)] = [
      ("over what was told", (tor, 5), (max, 9), nil, max),
      ("with nothing told", nil, (tor, 9), nil, tor),
      ("below what was told", (max, 5), (tor, 9), nil, max),
      ("below what was told, then the main device lowers", (max, 5), (tor, 9), (standard, 8), tor),
      ("after something newer was told", (standard, 12), (max, 9), nil, standard),
      ("then something older and higher arrives", nil, (tor, 9), (max, 8), max),
      ("then something older and lower arrives", (tor, 5), (max, 9), (standard, 8), max),
      ("then the main device tells a newer one", (tor, 5), (max, 9), (standard, 10), standard),
    ]
    for row in table {
      let directory = try TestDirectory()
      let store = DeviceStore(database: try openDatabase(in: directory))
      if let told = row.told {
        try await store.noteMainLevel(told.level, rev: told.rev, now: 0)
      }

      try await store.noteRaisedLevel(row.raised.level, rev: row.raised.rev)
      if let later = row.later {
        try await store.noteMainLevel(later.level, rev: later.rev, now: 0)
      }

      #expect(try await store.mainLevel() == row.held, "\(row.name)")
      withExtendedLifetime(directory) {}
    }
  }

  @Test("an item older than the one held of the main device is refused, the same one again is not")
  func ordered() async throws {
    let directory = try TestDirectory()
    let store = DeviceStore(database: try openDatabase(in: directory))
    #expect(try await store.noteMainLevel(1, rev: 5, now: 0))

    #expect(try await !store.noteMainLevel(2, rev: 4, now: 0))
    #expect(try await store.noteMainLevel(1, rev: 5, now: 0))
    #expect(try await store.mainLevel() == 1)
    withExtendedLifetime(directory) {}
  }

  @Test("a level told under a revision that is no clock's is not held")
  func farAhead() async throws {
    let directory = try TestDirectory()
    let store = DeviceStore(database: try openDatabase(in: directory))
    let ceiling = 1_000 + SyncStore.maxRevAhead

    #expect(try await !store.noteMainLevel(2, rev: ceiling + 1, now: 1_000))
    #expect(try await store.mainLevel() == nil)
    #expect(try await store.noteMainLevel(1, rev: ceiling, now: 1_000))

    // The clock was set back since: what is held is now too far ahead, and is written over
    #expect(try await store.noteMainLevel(0, rev: 500, now: 0))
    #expect(try await store.mainLevel() == 0)
    withExtendedLifetime(directory) {}
  }

  @Test("a raise left untaken goes with the last linked device")
  func untakenGoesWithTheLastDevice() async throws {
    let directory = try TestDirectory()
    let store = DeviceStore(database: try openDatabase(in: directory))
    for (id, peer) in [("d2", "p2"), ("d3", "p3"), ("shown", "")] {
      try await store.putOwnDevice(
        OwnDeviceRecord(
          id: id, name: id, platform: "ios", main: false, linkOurDid: "o-\(id)",
          linkPeerDid: peer))
    }
    try await store.noteUntakenLevel(2)

    try await store.deleteOwnDevice(id: "d2")
    #expect(try await store.untakenLevel() == 2)
    // A code still being shown is no device that could have raised anything
    try await store.deleteOwnDevice(id: "d3")

    #expect(try await store.untakenLevel() == nil)
    withExtendedLifetime(directory) {}
  }

  @Test("erasing the account's devices forgets both levels")
  func forgotten() async throws {
    let directory = try TestDirectory()
    let store = DeviceStore(database: try openDatabase(in: directory))
    try await store.noteMainLevel(1, rev: 5, now: 0)
    try await store.noteRaisedLevel(2, rev: 9)
    try await store.noteSentLevel(1)
    #expect(try await store.sentLevel() == 1)
    // The highest of the raises left untaken
    try await store.noteUntakenLevel(2)
    try await store.noteUntakenLevel(1)
    #expect(try await store.untakenLevel() == 2)

    try await store.deleteAllOwnDevices()

    #expect(try await store.mainLevel() == nil)
    #expect(try await store.sentLevel() == nil)
    #expect(try await store.untakenLevel() == nil)
    withExtendedLifetime(directory) {}
  }
}
