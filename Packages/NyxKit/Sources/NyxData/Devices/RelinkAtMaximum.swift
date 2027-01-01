import NyxDomain
import NyxFoundation
import NyxPersistence

/// The devices whose pair to the main one is no mailbox, which is what a device linked below Maximum
/// has: at Maximum they make no mailbox, and work there only once they are linked again.
/// nyx-android's `RelinkAtMaximum`.
///
/// The main device unlinks them only after the person said yes, and only while Maximum is in force,
/// where a removal tells no contact at once. The yes is noted before the level changes, so a run that
/// ended in between is finished by the next. No chat moves while one is to be unlinked or not yet
/// asked about (`holdsMoves`).
public struct RelinkAtMaximum: RelinkService, RelinkOnRaise {
  private let store: DeviceStore
  private let directory: DeviceDirectory
  private let routes: any MediatorRouteRepository
  private let isMailbox: @Sendable (_ ourDid: String) async throws -> Bool
  private let unlink: @Sendable (_ ownDeviceId: String) async -> UnlinkOutcome
  private let log = NyxLog(.chat)

  /// `isMailbox` must throw where it cannot tell: a device is never named for unlinking on a guess.
  public init(
    store: DeviceStore, directory: DeviceDirectory, routes: any MediatorRouteRepository,
    isMailbox: @escaping @Sendable (String) async throws -> Bool,
    unlink: @escaping @Sendable (String) async -> UnlinkOutcome
  ) {
    self.store = store
    self.directory = directory
    self.routes = routes
    self.isMailbox = isMailbox
    self.unlink = unlink
  }

  public func need() async throws -> RelinkNeed {
    let own = try await store.ownDevices()
    guard try await directory.isMain() else {
      guard let main = own.first(where: \.main) else { return RelinkNeed() }
      return RelinkNeed(
        thisDevice: try await !isMailbox(main.linkOurDid),
        asksByChat: try await store.mainHoldsUnmoved())
    }
    var devices: [RelinkDevice] = []
    // One that has not answered yet has no name and nothing on it
    for device in own where !device.main && !device.name.isEmpty {
      if try await !isMailbox(device.linkOurDid) {
        devices.append(RelinkDevice(id: device.id, name: device.name))
      }
    }
    return RelinkNeed(devices: devices)
  }

  public func atMaximum() async throws -> RelinkNeed {
    inForce ? try await need() : RelinkNeed()
  }

  public func unasked() async throws -> [RelinkDevice] {
    let stale = try await atMaximum().devices
    if stale.isEmpty { return [] }
    let asked = try await store.relinkKept().union(store.relinkOwed())
    return stale.filter { !asked.contains($0.id) }
  }

  /// Whether the chats stay where they are: a device is still on the way out, or the person has yet
  /// to say. A store that cannot be read holds them.
  public func holdsMoves() async -> Bool {
    do {
      if try await !store.relinkOwed().isEmpty { return true }
      return try await !unasked().isEmpty
    } catch {
      log.warning("The linked devices were not read: \(errorTypeName(error))")
      return true
    }
  }

  public func keep(_ ids: [String]) async throws {
    try await store.keepRelink(ids)
  }

  public func owe(_ ids: [String]) async throws {
    try await store.oweRelink(ids)
  }

  /// A yes for a device that is gone already, or that is refused, is forgotten. One that cannot be
  /// unlinked now stays noted and does not hold up the others.
  public func finish() async throws {
    try await store.dropRelinkOrphans()
    let owed = try await store.relinkOwed()
    // A level that could not be read reads as Maximum and may not be it: nothing is removed or
    // forgotten on it
    guard !owed.isEmpty, routes.isLevelKnown else { return }
    guard inForce else { return try await store.dropRelinkOwed() }
    // A raise that is not stored may be gone at the next start
    guard routes.storeRaise() else { return }
    // The mark goes with the device's row (`DeviceStore.deleteOwnDevice`)
    for id in owed.sorted() {
      switch await unlink(id) {
      case .removed, .removedUnreached: break
      case .refused: try await store.settleRelink(id: id)
      case .failed: log.warning("A device was not unlinked")
      }
    }
  }

  private var inForce: Bool {
    routes.isLevelChosen && routes.isLevelKnown && routes.privacyLevel.maxAnonymity
  }
}
