import FeatureLock
import Foundation
import NyxTestSupport
import Testing

@testable import NyxAppCore

/// The app lock's file of the last trip to the background, which the next process reads, and
/// its lifecycle over the process's.
struct FileAppLockBackgroundStoreTests {
  let directory = FileManager.default.temporaryDirectory
    .appending(path: "AppLockStore-\(UUID().uuidString)", directoryHint: .isDirectory)

  @Test("should keep nothing until a trip to the background is saved")
  func emptyAtFirst() throws {
    #expect(try FileAppLockBackgroundStore(directory: directory).load() == nil)
  }

  @Test("should give the next process the time this one saved")
  func roundTrip() throws {
    let wall = Date(timeIntervalSince1970: 1_790_000_000.25)

    FileAppLockBackgroundStore(directory: directory).save(wall)

    #expect(try FileAppLockBackgroundStore(directory: directory).load() == wall)
  }

  @Test("should keep the last trip only")
  func lastTripWins() throws {
    let store = FileAppLockBackgroundStore(directory: directory)

    store.save(Date(timeIntervalSince1970: 1))
    store.save(Date(timeIntervalSince1970: 2))

    #expect(try store.load() == Date(timeIntervalSince1970: 2))
  }

  @Test("should keep nothing after a clear")
  func clear() throws {
    let store = FileAppLockBackgroundStore(directory: directory)
    store.save(Date(timeIntervalSince1970: 1))

    store.clear()

    #expect(try store.load() == nil)
  }

  @Test("should throw for a record that is not a time, so the lock fails closed")
  func unreadableRecord() throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("not a time".utf8).write(
      to: directory.appending(path: FileAppLockBackgroundStore.fileName))

    #expect(throws: FileAppLockBackgroundStore.UnreadableRecord.self) {
      try FileAppLockBackgroundStore(directory: directory).load()
    }
  }

  @Test("should keep the record out of backups")
  func excludedFromBackup() throws {
    FileAppLockBackgroundStore(directory: directory).save(Date(timeIntervalSince1970: 1))

    let values = try directory.appending(path: FileAppLockBackgroundStore.fileName)
      .resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
  }
}

@MainActor
struct ProcessAppLockLifecycleTests {
  @Test("should report each move of the process to the app lock, in order")
  func reportsMoves() {
    let process = FakeProcessLifecycle()
    let events = EventLog()

    ProcessAppLockLifecycle(lifecycle: process).observe { events.append($0) }
    process.foreground()
    process.background()
    process.foreground()

    #expect(events.events == [.foreground, .background, .foreground])
  }

  @MainActor
  final class EventLog {
    private(set) var events: [AppLockLifecycleEvent] = []

    func append(_ event: AppLockLifecycleEvent) { events.append(event) }
  }
}
