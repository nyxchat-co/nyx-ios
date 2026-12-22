import NyxDomain
import NyxFixtures
import NyxTestSupport
import Testing
import os

@testable import NyxTor

/// `TorBridgeStore`: the bridge choice in the encrypted preferences, and what a damaged entry reads
/// as. The port of nyx-android's `TorBridgeStoreTest`, with the reads and writes that can throw.
@Suite
struct TorBridgeStoreTests {
  private let preferences = InMemoryAutoDownloadPreferences()
  private let secondLine = "Bridge webtunnel 192.0.2.6:443 \(String(repeating: "2", count: 40))"

  private var store: TorBridgeStore { TorBridgeStore(preferences: preferences) }

  private func webtunnel() throws -> TorBridgeChoice {
    TorBridgeChoice(
      webtunnel: try .parse([OnionFixtures.webtunnelLine, secondLine].joined(separator: "\n")))
  }

  @Test("nothing stored reads as the default choice")
  func nothingStored() throws {
    #expect(try store.current() == TorBridgeChoice())
  }

  @Test("each choice reads back as it was saved")
  func roundTrip() throws {
    for choice in [try webtunnel(), TorBridgeChoice()] {
      try store.save(choice)

      #expect(try store.current() == choice)
    }
  }

  @Test("removing the lines drops them from the preferences")
  func removingTheLinesDropsThem() throws {
    try store.save(try webtunnel())
    try store.save(TorBridgeChoice())

    #expect(
      !preferences.values.values.contains { $0.contains("192.0.2.5") },
      "a bridge address is not kept once it is not in use")
  }

  @Test(
    "an entry this build cannot read throws, and is not read as no bridge",
    arguments: [
      "not json",
      #"{"always":false,"lines":["obfs4 192.0.2.1:443"]}"#,
      #"{"always":false,"lines":[]}"#,
    ])
  func unreadableEntry(entry: String) throws {
    preferences.values = ["tor_bridge": entry]

    #expect(throws: UnreadableBridgeChoiceError.self) { try store.current() }
  }

  @Test("a choice is one entry, so a refused write cannot leave half of it")
  func oneEntry() throws {
    try store.save(try webtunnel())

    #expect(preferences.values.keys.sorted() == ["tor_bridge"])
    try store.save(TorBridgeChoice())
    #expect(preferences.values.keys.sorted() == ["tor_bridge"])
    #expect(!preferences.values["tor_bridge", default: ""].contains("192.0.2.5"))
  }

  @Test("preferences that cannot be read throw, and are not read as no bridge")
  func unreadablePreferencesThrow() throws {
    let failing = FailingPreferences(wrapping: preferences)
    try TorBridgeStore(preferences: preferences).save(try webtunnel())
    failing.failReads = true

    #expect(throws: FailingPreferences.Failure.self) {
      try TorBridgeStore(preferences: failing).current()
    }
  }

  @Test("a refused write throws and saves nothing")
  func refusedWrite() throws {
    let failing = FailingPreferences(wrapping: preferences)
    failing.failWrites = true

    #expect(throws: FailingPreferences.Failure.self) {
      try TorBridgeStore(preferences: failing).save(TorBridgeChoice())
    }
    #expect(preferences.values.isEmpty)
  }

  @Test("a saved choice is handed to the copy, and mirror() hands the stored one on again")
  func copiesTheChoice() throws {
    let copied = OSAllocatedUnfairLock(initialState: [TorBridgeChoice]())
    let store = TorBridgeStore(
      preferences: preferences, copy: { setting in copied.withLock { $0.append(setting) } })

    let choice = try webtunnel()

    try store.save(choice)
    try store.mirror()

    #expect(copied.withLock { $0 } == [choice, choice])
  }

  @Test("the copy is written before the choice, and a failed copy is cleared and saves nothing")
  func failedCopyIsCleared() throws {
    struct CopyFailed: Error {}
    let cleared = OSAllocatedUnfairLock(initialState: 0)
    let store = TorBridgeStore(
      preferences: preferences, copy: { _ in throw CopyFailed() },
      clearCopy: { cleared.withLock { $0 += 1 } })

    #expect(throws: CopyFailed.self) { try store.save(TorBridgeChoice()) }

    #expect(cleared.withLock { $0 } == 1)
    #expect(preferences.values.isEmpty)
  }
}
