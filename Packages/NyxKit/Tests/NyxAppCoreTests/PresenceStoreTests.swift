import Foundation
import NyxDomain
import Testing
import UserNotifications

@testable import NyxAppCore

/// The presence check's file and the notifications it asks the system for.
struct PresenceStoreTests {
  private let directory = FileManager.default.temporaryDirectory
    .appending(path: "presence-\(UUID().uuidString)", directoryHint: .isDirectory)

  private let state = PresenceState(
    enabled: true, intervalMs: PresenceInterval.days7.millis, usedMs: 5, anchorElapsedMs: 6,
    anchorBoot: "boot", anchorWallMs: 7, remindedStage: 1)

  @Test("a saved state reads back, and delete leaves nothing, also when there was nothing")
  func roundTrip() {
    let store = FilePresenceStateStore(directory: directory)
    defer { try? FileManager.default.removeItem(at: directory) }

    #expect(store.current() == nil)
    #expect(store.save(state))
    #expect(store.current() == state)
    #expect(store.delete())
    #expect(store.current() == nil)
    #expect(store.delete())
  }

  @Test("a file that is not a state reads as none")
  func damagedFile() throws {
    let store = FilePresenceStateStore(directory: directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("nope".utf8).write(
      to: directory.appending(path: FilePresenceStateStore.fileName, directoryHint: .notDirectory))

    #expect(store.current() == nil)
  }

  @Test(
    "each reminder alerts with a sound under a stage identifier of its own, and says nothing of an erase"
  )
  func reminderRequest() throws {
    let request = SystemPresenceScheduler.request(
      identifier: SystemPresenceScheduler.notificationIdentifier(stage: 2), delayMs: 5_000)

    #expect(request.identifier == "nyx.reminder.2")
    #expect(request.content.sound != nil)
    #expect(!request.content.title.localizedCaseInsensitiveContains("erase"))
    #expect(!request.content.body.localizedCaseInsensitiveContains("erase"))
    let trigger = try #require(request.trigger as? UNTimeIntervalNotificationTrigger)
    #expect(trigger.timeInterval == 5)
  }
}
