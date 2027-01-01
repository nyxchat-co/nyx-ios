import Foundation
import NyxDomain
import NyxPersistence
import NyxProtocol

/// The seats of a call, from the device lists this account holds and the identity keys its ratchet
/// pinned.
public struct DeviceGroupCallSeats: GroupCallSeats {
  private let directory: DeviceDirectory
  private let store: DeviceStore
  private let mayCall: @Sendable (String) async -> Bool

  /// `mayCall` is `LinkedCallRule.allows`, asked of the DID of this linked device.
  public init(
    directory: DeviceDirectory, store: DeviceStore,
    mayCall: @escaping @Sendable (String) async -> Bool = { _ in true }
  ) {
    self.directory = directory
    self.store = store
    self.mayCall = mayCall
  }

  /// A DID of a linked device that no call is taken from is no seat.
  public func ours(root: String) async -> String? {
    guard let seat = await standing(root: root) else { return nil }
    // Only a main device sits under the root, and it takes a call from any
    if seat.utf8.elementsEqual(root.utf8) { return seat }
    return await mayCall(seat) ? seat : nil
  }

  /// A store that cannot be read seats nobody: a linked device must not pass for the main one.
  public func standing(root: String) async -> String? {
    do {
      if let device = try await store.thisDevice(root: root) { return device }
      return try await directory.isMain() ? root : nil
    } catch {
      return nil
    }
  }

  /// The roots alone where the lists cannot be read.
  public func of(roots: [String]) async -> [String: String] {
    let targets = try? await directory.fanOut(roots)
    return Dictionary(
      targets?.map { ($0.did, $0.root) } ?? roots.map { ($0, $0) },
      uniquingKeysWith: { first, _ in first })
  }

  /// A linked device holds no rows for the account's other devices: they are named in the list of
  /// its own root.
  public func siblings(root: String, ours: String) async -> Set<String> {
    let linked = (try? await directory.peerDevices(root)) ?? []
    let listed = (try? await directory.ownList(root)).map { DeviceListBlob.devices(of: $0) } ?? []
    return Set([root] + linked + listed).subtracting([ours])
  }

  public func changes(ours: String) -> AsyncStream<[String: Data]> {
    let source = store.observeSeats(ourDid: ours)
    return AsyncStream { continuation in
      let task = Task {
        var last: DeviceSeatFacts?
        do {
          for try await facts in source where facts != last {
            last = facts
            continuation.yield(facts.peerKeys)
          }
        } catch {}
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}
