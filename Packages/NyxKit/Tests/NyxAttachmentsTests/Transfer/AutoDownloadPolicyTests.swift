import NyxData
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// `AutoDownloadPolicy` against the table of `docs/protocols/attachments.md`, "On the device", the
/// settings that change it, and the per-sender cap of the attachments protocol ("Automatic
/// downloads"): every cell, the 10 MiB image rule, metered against unmetered, the cap of 50 per
/// sender DID per UTC day, kept across a new process, and whistle threads never. The port of
/// nyx-android's `AutoDownloadPolicyTest`, case for case.
@Suite(.timeLimit(.minutes(1)))
struct AutoDownloadPolicyTests {
  static let day: Int64 = 86_400_000
  static let tenMiB: Int64 = 10 * 1024 * 1024
  static let small: Int64 = 483_328
  static let sender = "did:peer:2.Ez6LSsender"
  static let otherSender = "did:peer:2.Ez6LSother"

  let now = OSAllocatedUnfairLock(initialState: 20_000 * AutoDownloadPolicyTests.day + 5_000)
  let preferences = InMemoryAutoDownloadPreferences()
  let policy: AutoDownloadPolicy

  init() {
    let now = now
    policy = testAutoDownloadPolicy(preferences: preferences) { now.withLock { $0 } }
  }

  private func decide(
    _ conversation: ConversationType, _ kind: AttachmentKind, _ network: DownloadNetwork,
    _ sender: String = sender
  ) async throws -> AutoDownloadDecision {
    try await policy.decide(conversation, kind, Self.small, network, sender)
  }

  @Test("should hold every cell of the defaults table")
  func holdsTheDefaultsTable() async throws {
    let table: [(ConversationType, AttachmentKind, AutoDownloadRule)] = [
      (.direct, .voice, .always),
      (.direct, .image, .always),
      (.direct, .video, .never),
      (.direct, .file, .never),
      (.group, .voice, .always),
      (.group, .image, .unmeteredOnly),
      (.group, .video, .never),
      (.group, .file, .never),
      (.whistle, .voice, .never),
      (.whistle, .image, .never),
      (.whistle, .video, .never),
      (.whistle, .file, .never),
      (.noteToSelf, .voice, .always),
      (.noteToSelf, .image, .always),
      (.noteToSelf, .video, .always),
      (.noteToSelf, .file, .always),
    ]
    #expect(
      Set(table.map { "\($0.0)/\($0.1)" }).count
        == ConversationType.allCases.count * AttachmentKind.allCases.count,
      "every conversation and kind is in the table")
    for (conversation, kind, rule) in table {
      #expect(
        try await policy.rule(conversation, kind, Self.small) == rule, "\(conversation) \(kind)")
    }
  }

  @Test("should download a direct image of up to 10 MiB and leave a larger one to a tap")
  func directImageBound() async throws {
    #expect(try await policy.rule(.direct, .image, Self.tenMiB) == .always)
    #expect(try await policy.rule(.direct, .image, Self.tenMiB + 1) == .never)
    // Measured by the padded size, which is what the download moves, not by the size a sender
    // claims
    #expect(try await policy.rule(.direct, .image, 104_857_600) == .never)
  }

  @Test("should hold the 10 MiB rule to direct images only")
  func boundIsForDirectImagesOnly() async throws {
    #expect(try await policy.rule(.direct, .voice, Self.tenMiB + 1) == .always)
    #expect(try await policy.rule(.group, .image, Self.tenMiB + 1) == .unmeteredOnly)
  }

  @Test(
    "should download always on any network, unmetered only on an unmetered one, and never without a tap"
  )
  func decidesByNetwork() async throws {
    // Always
    #expect(try await decide(.direct, .voice, .metered) == .download)
    #expect(try await decide(.direct, .image, .unmetered) == .download)
    // Unmetered only
    #expect(try await decide(.group, .image, .metered) == .wait)
    #expect(try await decide(.group, .image, .unmetered) == .download)
    // Never
    #expect(try await decide(.direct, .video, .unmetered) == .tap)
    #expect(try await decide(.group, .file, .unmetered) == .tap)
    // No network: nothing now, the next network decides
    #expect(try await decide(.direct, .voice, .none) == .wait)
  }

  @Test("should never download in a whistle thread, whatever the network")
  func neverInAWhistleThread() async throws {
    for network in DownloadNetwork.allCases {
      for kind in AttachmentKind.allCases {
        #expect(try await decide(.whistle, kind, network) == .tap, "\(kind) on \(network)")
      }
    }
  }

  // MARK: - The settings

  @Test("should decide by the settings once a cell is changed")
  func decidesBySettings() async throws {
    // Given - voice in direct conversations on unmetered networks only, group images never, direct
    // files always
    let settings = AutoDownloadSettingsRepositoryImpl(preferences: preferences)
    _ = try await settings.setRule(type: .direct, kind: .voice, rule: .unmeteredOnly)
    _ = try await settings.setRule(type: .group, kind: .image, rule: .never)
    _ = try await settings.setRule(type: .direct, kind: .file, rule: .always)

    // When / Then
    #expect(try await decide(.direct, .voice, .metered) == .wait)
    #expect(try await decide(.direct, .voice, .unmetered) == .download)
    #expect(try await decide(.group, .image, .unmetered) == .tap)
    #expect(try await decide(.direct, .file, .metered) == .download)
  }

  @Test("should keep the 10 MiB bound of a direct image whatever its setting")
  func keepsTheBoundWhateverTheSetting() async throws {
    // Given
    _ = try await AutoDownloadSettingsRepositoryImpl(preferences: preferences).setRule(
      type: .direct, kind: .image, rule: .unmeteredOnly)

    // When / Then
    #expect(try await policy.rule(.direct, .image, Self.tenMiB) == .unmeteredOnly)
    #expect(try await policy.rule(.direct, .image, Self.tenMiB + 1) == .never)
  }

  // MARK: - The cap

  @Test("should download at most 50 a day from one sender and leave the rest to a tap")
  func capsEachSender() async throws {
    // When
    var decisions: [AutoDownloadDecision] = []
    for _ in 0..<51 { decisions.append(try await decide(.direct, .voice, .unmetered)) }

    // Then
    #expect(Array(decisions.prefix(50)) == Array(repeating: .download, count: 50))
    #expect(decisions.last == .tap)
  }

  @Test("should keep the day's count in a new process")
  func keepsTheCountInANewProcess() async throws {
    // Given - 30 today, then the process dies
    for _ in 0..<30 { _ = try await decide(.direct, .voice, .unmetered) }

    // When - a new process on the same day, over what was stored
    let now = now
    let restarted = testAutoDownloadPolicy(preferences: preferences) { now.withLock { $0 } }
    var decisions: [AutoDownloadDecision] = []
    for _ in 0..<21 {
      decisions.append(
        try await restarted.decide(.direct, .voice, Self.small, .unmetered, Self.sender))
    }

    // Then - 20 more, not 50
    #expect(Array(decisions.prefix(20)) == Array(repeating: .download, count: 20))
    #expect(decisions.last == .tap)
  }

  @Test("should count each sender DID on its own")
  func countsEachSenderOnItsOwn() async throws {
    // Given
    for _ in 0..<50 { _ = try await decide(.group, .voice, .metered) }

    // When / Then
    #expect(try await decide(.group, .voice, .metered) == .tap)
    #expect(try await decide(.group, .voice, .metered, Self.otherSender) == .download)
  }

  @Test("should start each sender's count again on the next UTC day")
  func startsAgainNextDay() async throws {
    // Given - the cap reached a second before midnight UTC
    now.withLock { $0 = 20_001 * Self.day - 1_000 }
    for _ in 0..<50 { _ = try await decide(.direct, .voice, .metered) }
    #expect(try await decide(.direct, .voice, .metered) == .tap)

    // When
    now.withLock { $0 = 20_001 * Self.day }

    // Then
    #expect(try await decide(.direct, .voice, .metered) == .download)
  }

  @Test("should count only what it lets download")
  func countsOnlyDownloads() async throws {
    // Given - waits and taps cost nothing
    for _ in 0..<60 { _ = try await decide(.group, .image, .metered) }
    for _ in 0..<60 { _ = try await decide(.direct, .video, .unmetered) }

    // When / Then
    #expect(try await decide(.direct, .voice, .metered) == .download)
  }
}
