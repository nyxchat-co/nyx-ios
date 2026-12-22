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
