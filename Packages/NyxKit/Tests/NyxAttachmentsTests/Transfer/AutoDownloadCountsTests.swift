import Foundation
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `AutoDownloadCounts` (`docs/protocols/attachments.md`, "On the device"): the day's counts per
/// sender DID outlive the process that took them, only today's are kept, and no DID is stored, only
/// a tag under a key of the day that the next day replaces. The port of nyx-android's
/// `AutoDownloadCountsTest`, case for case.
@Suite(.timeLimit(.minutes(1)))
struct AutoDownloadCountsTests {
  static let day: Int64 = 86_400_000
  static let sender = "did:peer:2.Ez6LSsender"
  static let otherSender = "did:peer:2.Ez6LSother"
  static let cap = 3

  let now = OSAllocatedUnfairLock(initialState: 20_000 * AutoDownloadCountsTests.day + 5_000)
  let preferences = InMemoryAutoDownloadPreferences()

  private func counts() -> AutoDownloadCounts {
    let now = now
    return AutoDownloadCounts(
      preferences: preferences, clock: { now.withLock { $0 } },
      random: { Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }) })
  }

  /// The part after the last `|`, as Kotlin's `substringAfterLast('|')`.
  private static func afterLastBar(_ text: String) -> String {
    text.split(separator: "|", omittingEmptySubsequences: false).last.map(String.init) ?? text
  }

  @Test("should take up to the cap and then refuse, counting nothing more")
  func takesUpToTheCap() async throws {
    // Given
    let counts = counts()

    // When
    var taken: [Bool] = []
    for _ in 0..<(Self.cap + 2) { taken.append(try await counts.take(Self.sender, cap: Self.cap)) }

    // Then
    #expect(taken == [true, true, true, false, false])
  }

  @Test("should go on from the stored count in a new process on the same day")
  func goesOnInANewProcess() async throws {
    // Given
    for _ in 0..<2 { _ = try await counts().take(Self.sender, cap: Self.cap) }

    // When - each take in a process of its own
    let third = try await counts().take(Self.sender, cap: Self.cap)
    let fourth = try await counts().take(Self.sender, cap: Self.cap)

    // Then
    #expect(third)
    #expect(!fourth)
  }

  @Test("should count each sender on its own")
  func countsEachSender() async throws {
    // Given
    let counts = counts()
    for _ in 0..<Self.cap { _ = try await counts.take(Self.sender, cap: Self.cap) }

    // When / Then
    #expect(try await !counts.take(Self.sender, cap: Self.cap))
    #expect(try await counts.take(Self.otherSender, cap: Self.cap))
  }

  @Test("should start again on the next UTC day, keeping nothing of the day before")
  func startsAgainNextDay() async throws {
    // Given - the cap reached on one day
    let counts = counts()
    for _ in 0..<Self.cap { _ = try await counts.take(Self.sender, cap: Self.cap) }
    _ = try await counts.take(Self.otherSender, cap: Self.cap)
    let yesterday = try #require(preferences.values.values.first)
    #expect(preferences.values.count == 1)

    // When
    now.withLock { $0 += Self.day }
    let taken = try await counts.take(Self.sender, cap: Self.cap)

    // Then - one sender today, under a new key: yesterday's tags are gone and nothing links them
    // to today's
    #expect(taken)
    #expect(preferences.values.count == 1)
    let today = try #require(preferences.values.values.first)
    let todayEntries = Self.afterLastBar(today).split(
      separator: ",", omittingEmptySubsequences: false)
    #expect(todayEntries.count == 1)
    let yesterdayTags = Self.afterLastBar(yesterday).split(separator: ",").map {
      String($0.split(separator: "=", omittingEmptySubsequences: false)[0])
    }
    let todayTag = String(
      todayEntries[0].split(separator: "=", omittingEmptySubsequences: false)[0])
    #expect(!yesterdayTags.contains(todayTag))
    let yesterdayKey = yesterday.split(separator: "|", omittingEmptySubsequences: false)[2]
    let todayKey = today.split(separator: "|", omittingEmptySubsequences: false)[2]
    #expect(yesterdayKey != todayKey)
  }

  @Test("should store no DID")
  func storesNoDid() async throws {
    // When
    _ = try await counts().take(Self.sender, cap: Self.cap)
    _ = try await counts().take(Self.otherSender, cap: Self.cap)

    // Then
    let stored = preferences.values.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
    #expect(!stored.contains(Self.sender))
    #expect(!stored.contains(Self.otherSender))
    #expect(!stored.contains("did:"))
  }

  @Test("should start the day again from a stored value that does not read")
  func startsAgainFromAnUnreadableValue() async throws {
    // Given
    preferences.values["auto_download_counts"] = "1|not a day|key|"

    // When / Then
    #expect(try await counts().take(Self.sender, cap: Self.cap))
    #expect(preferences.values["auto_download_counts"]?.hasPrefix("1|20000|") == true)
  }
}
