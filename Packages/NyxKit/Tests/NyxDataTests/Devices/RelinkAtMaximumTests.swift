import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// The devices linked below Maximum: which they are, when they hold the chats and when they go.
@Suite(.timeLimit(.minutes(1)))
struct RelinkAtMaximumTests {
  private struct Unread: Error {}

  private let storage: TestDatabase
  private let unlinked = OSAllocatedUnfairLock(initialState: [String]())

  init() throws {
    storage = try TestDatabase()
  }

  /// A pair over `mb-` is a mailbox. `failing` cannot be unlinked now and `refusing` is not to be;
  /// the others leave their row.
  private func relink(
    _ routes: FakeMediatorRouteRepository = FakeMediatorRouteRepository(level: .maximum),
    unreadable: Bool = false, failing: Set<String> = [], refusing: Set<String> = []
  ) -> RelinkAtMaximum {
    let store = storage.deviceStore
    return RelinkAtMaximum(
      store: store, directory: DeviceDirectory(store: store), routes: routes,
      isMailbox: { did in
        if unreadable { throw Unread() }
        return did.hasPrefix("mb-")
      },
      unlink: { [unlinked] id in
        unlinked.withLock { $0.append(id) }
        if failing.contains(id) { return .failed }
        if refusing.contains(id) { return .refused }
        try? await store.deleteOwnDevice(id: id)
        return .removed
      })
  }

  private func pair(_ id: String, name: String? = nil, main: Bool = false, ours: String? = nil)
    async throws
  {
    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: id, name: name ?? id, platform: "ios", main: main, linkOurDid: ours ?? "plain-\(id)",
        linkPeerDid: "peer-\(id)"))
  }

  /// A tablet and a Mac linked below Maximum, a phone linked at it, and one that never answered.
  private func givenDevices() async throws {
    try await pair("d1")
    try await pair("d2")
    try await pair("d3", ours: "mb-d3")
    try await pair("d4", name: "")
  }

  @Test(
    "the main device names the devices whose pair is no mailbox, a linked one says it of itself")
  func whoIsNamed() async throws {
    try await givenDevices()
    #expect(try await relink().need().devices.map(\.id) == ["d1", "d2"])
    #expect(try await relink().need().thisDevice == false)

    for id in ["d1", "d2", "d3", "d4"] { try await storage.deviceStore.deleteOwnDevice(id: id) }
    try await pair("main", main: true)
    #expect(try await relink().need() == RelinkNeed(thisDevice: true))

    try await pair("main", main: true, ours: "mb-main")
    #expect(try await relink().need() == RelinkNeed())

    // One whose main device keeps reports asks for its chats one by one
    try await storage.deviceStore.noteMainHoldsUnmoved()
    #expect(try await relink().need() == RelinkNeed(asksByChat: true))
  }

  @Test("nothing is asked but at a Maximum that was chosen and read")
  func onlyInForce() async throws {
    try await givenDevices()
    let unread = FakeMediatorRouteRepository(level: .maximum)
    unread.levelUnread()

    for routes in [
      FakeMediatorRouteRepository(level: .tor), FakeMediatorRouteRepository(chosen: false), unread,
    ] {
      #expect(try await relink(routes).atMaximum() == RelinkNeed())
      #expect(await relink(routes).holdsMoves() == false)
    }
    #expect(try await relink().atMaximum().devices.count == 2)
  }

  @Test("chats are held while a device is not asked about or not yet unlinked, not once kept")
  func holds() async throws {
    try await givenDevices()
    #expect(await relink().holdsMoves())

    try await relink().keep(["d1"])
    #expect(try await relink().unasked().map(\.id) == ["d2"])
    #expect(await relink().holdsMoves())

    try await relink().keep(["d2"])
    #expect(try await relink().unasked().isEmpty)
    #expect(await relink().holdsMoves() == false)
    // Kept, it is still marked on its row
    #expect(try await relink().atMaximum().devices.count == 2)

    try await relink().owe(["d2"])
    #expect(await relink().holdsMoves())
  }

  @Test("devices that cannot be read name nobody and hold the chats")
  func unreadHolds() async throws {
    try await givenDevices()

    await #expect(throws: Unread.self) { _ = try await relink(unreadable: true).need() }
    #expect(await relink(unreadable: true).holdsMoves())
  }

  @Test("a yes unlinks once the raise is stored, and one that fails leaves the others to go")
  func finishUnlinks() async throws {
    try await givenDevices()
    try await relink().owe(["d2", "d1"])
    let unstored = FakeMediatorRouteRepository(level: .tor)
    unstored.raiseUnstored(true)
    _ = await unstored.setPrivacyLevel(.maximum)

    try await relink(unstored).finish()
    #expect(unlinked.withLock { $0 }.isEmpty)

    try await relink(failing: ["d1"]).finish()
    #expect(unlinked.withLock { $0 } == ["d1", "d2"])
    #expect(try await storage.deviceStore.relinkOwed() == ["d1"])

    try await relink().finish()
    #expect(unlinked.withLock { $0 } == ["d1", "d2", "d1"])
    #expect(try await storage.deviceStore.relinkOwed().isEmpty)
  }

  @Test("a yes the removal refuses is forgotten, and the device is asked about again")
  func refusedYesIsSettled() async throws {
    try await givenDevices()
    try await relink().owe(["d1"])

    try await relink(refusing: ["d1"]).finish()

    #expect(unlinked.withLock { $0 } == ["d1"])
    #expect(try await storage.deviceStore.relinkOwed().isEmpty)
    #expect(try await relink().unasked().map(\.id) == ["d1", "d2"])
  }

  @Test("a yes for a device that is gone already is forgotten and holds no chat")
  func goneDeviceHoldsNothing() async throws {
    try await givenDevices()
    try await relink().keep(["d1", "d2"])
    try await relink().owe(["gone"])
    #expect(await relink().holdsMoves())

    try await relink().finish()

    #expect(try await storage.deviceStore.relinkOwed().isEmpty)
    #expect(await relink().holdsMoves() == false)
    #expect(unlinked.withLock { $0 }.isEmpty)
    #expect(try await storage.deviceStore.relinkKept() == ["d1", "d2"])
  }

  @Test("the answers go with a device's row, and with all of them when this device leaves")
  func answersGoWithTheDevices() async throws {
    try await givenDevices()
    try await relink().owe(["d1"])
    try await relink().keep(["d2"])

    try await storage.deviceStore.deleteAllOwnDevices()

    #expect(try await storage.deviceStore.relinkOwed().isEmpty)
    #expect(try await storage.deviceStore.relinkKept().isEmpty)
  }

  @Test("a level that did not take forgets the yes, and one that cannot be read keeps it")
  func belowUnlinksNothing() async throws {
    try await givenDevices()
    try await relink().owe(["d1"])
    let unread = FakeMediatorRouteRepository(level: .tor)
    unread.levelUnread()

    try await relink(unread).finish()
    #expect(try await storage.deviceStore.relinkOwed() == ["d1"])

    try await relink(FakeMediatorRouteRepository(level: .tor)).finish()
    #expect(try await storage.deviceStore.relinkOwed().isEmpty)
    #expect(unlinked.withLock { $0 }.isEmpty)
  }
}
