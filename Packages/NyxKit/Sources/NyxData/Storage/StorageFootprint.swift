import Foundation
import NyxDomain
import NyxPersistence

/// The size of the files outside the attachment store, as they are on disk.
public struct StorageFootprint: Sendable {
  private let databaseFiles: @Sendable () -> [URL]
  private let cacheDirectories: @Sendable () -> [URL]

  /// The footprint over the files and directories the closures name, each read when it is asked.
  public init(
    databaseFiles: @escaping @Sendable () -> [URL],
    cacheDirectories: @escaping @Sendable () -> [URL]
  ) {
    self.databaseFiles = databaseFiles
    self.cacheDirectories = cacheDirectories
  }

  /// The app's: the encrypted database with its `-wal` and `-shm` files, in `databaseDirectory`
  /// (`db/` of Application Support unless a test names another), and the caches and temporary
  /// directories of the app's container.
  public static func app(databaseDirectory: URL? = nil) -> StorageFootprint {
    StorageFootprint(
      databaseFiles: {
        // The encrypted database and its -wal and -shm files; other libraries keep their own
        // beside it
        guard let directory = databaseDirectory ?? (try? NyxDatabase.defaultDirectory()) else {
          return []
        }
        let path = directory.path(percentEncoded: false)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        return names.filter { $0.hasPrefix(NyxDatabase.fileName) }.map {
          directory.appending(path: $0, directoryHint: .notDirectory)
        }
      },
      cacheDirectories: { [URL.cachesDirectory, URL.temporaryDirectory] })
  }

  /// The bytes of the database files; a missing file counts for none.
  public func databaseBytes() -> Int64 {
    databaseFiles().reduce(into: Int64(0)) { total, file in total &+= Self.length(of: file) }
  }

  /// The bytes under the cache directories, whatever they hold.
  public func cacheBytes() -> Int64 {
    cacheDirectories().reduce(into: Int64(0)) { total, directory in
      total &+= Self.size(of: directory)
    }
  }

  /// The length of the file at `url`, a file's own bytes or the sum under a directory.
  private static func size(of url: URL) -> Int64 {
    var isDirectory: ObjCBool = false
    let path = url.path(percentEncoded: false)
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return 0 }
    if !isDirectory.boolValue { return length(of: url) }
    var total: Int64 = 0
    let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
    while let file = walk?.nextObject() as? URL { total &+= length(of: file) }
    return total
  }

  /// The length of the regular file at `url`, 0 for a directory or a file that is not there.
  private static func length(of url: URL) -> Int64 {
    guard
      let attributes = try? FileManager.default.attributesOfItem(
        atPath: url.path(percentEncoded: false)),
      attributes[.type] as? FileAttributeType == .typeRegular,
      let size = attributes[.size] as? NSNumber
    else { return 0 }
    return size.int64Value
  }
}

/// The file system's view of the phone's main storage, which holds Nyx's private data: nyx-android's
/// `DataPartitionSpace`.
public struct DataPartitionSpace: FreeSpaceSource {
  private let volume: URL

  /// The space of the volume that holds `volume`, the app's container unless a test names another.
  public init(volume: URL = URL.homeDirectory) {
    self.volume = volume
  }

  /// The volume's URL as the file system sees it now: a `URL` caches the resource values it was
  /// asked for, and the free space is read again and again.
  private var uncachedVolume: URL {
    URL(filePath: volume.path(percentEncoded: false), directoryHint: .isDirectory)
  }

  public func totalBytes() -> Int64 {
    let values = try? uncachedVolume.resourceValues(forKeys: [.volumeTotalCapacityKey])
    return Int64(values?.volumeTotalCapacity ?? 0)
  }

  /// What the system would let Nyx use, which counts what it can purge to make room, as the
  /// Settings app does (`volumeAvailableCapacityForImportantUsage`); the plain free space when the
  /// system gives no such figure. Reads the file system, so not on the main thread.
  public func freeBytes() -> Int64 {
    let volume = uncachedVolume
    if let values = try? volume.resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey
    ]), let important = values.volumeAvailableCapacityForImportantUsage {
      return important
    }
    let plain = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityKey])
    return Int64(plain?.volumeAvailableCapacity ?? 0)
  }
}
