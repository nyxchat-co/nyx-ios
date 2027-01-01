import NyxDomain
import NyxFoundation
import NyxPersistence

/// The person says, after a removal, that the removed device was lost or stolen: what the removal
/// left held or waiting goes now, as if they had said so then (`UnlinkDeviceUseCase`). No removed
/// device is listed any more, so it is said of them all. nyx-android's `DeclareLostUseCase`.
public struct DeclareLostUseCase: Sendable {
  private let store: DeviceStore
  private let directory: DeviceDirectory
  private let closes: OwedCloses
  private let flush: @Sendable () async -> Void

  public init(
    store: DeviceStore, directory: DeviceDirectory, closes: OwedCloses,
    flush: @escaping @Sendable () async -> Void
  ) {
    self.store = store
    self.directory = directory
    self.closes = closes
    self.flush = flush
  }

  /// In a task of its own: what was confirmed is finished when the screen that asked is left.
  public func callAsFunction() async {
    await Task { await declare() }.value
  }

  private func declare() async {
    do {
      guard try await directory.isMain() else { return }
      try await store.tellRemovalsNow()
      try await closes.hurry()
    } catch {
      NyxLog(.chat).warning("A device was not said to be lost: \(errorTypeName(error))")
      return
    }
    await closes.run()
    await flush()
  }
}
