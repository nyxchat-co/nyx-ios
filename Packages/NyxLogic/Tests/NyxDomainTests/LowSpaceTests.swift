import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// The low-space rule and its banner use cases: the port of nyx-android's `LowSpaceTest`, case for
/// case.
@Suite(.timeLimit(.minutes(1)))
struct LowSpaceTests {
  private let gib: Int64 = 1 << 30

  @Test("a big phone is low under 1 GiB, not under 10 percent")
  func bigPhone() {
    let total = 256 * gib
    #expect(LowSpacePolicy.isLow(freeBytes: gib - 1, totalBytes: total))
    #expect(!LowSpacePolicy.isLow(freeBytes: gib, totalBytes: total))
    // 10% of 256 GiB is 25.6 GiB, and 20 GiB free is still enough: the smaller threshold wins
    #expect(!LowSpacePolicy.isLow(freeBytes: 20 * gib, totalBytes: total))
  }

  @Test("a small phone is low under 10 percent, not under 1 GiB")
  func smallPhone() {
    let total = 8 * gib
    // 10% of 8 GiB is 0.8 GiB, the smaller threshold
    #expect(LowSpacePolicy.isLow(freeBytes: total / 10 - 1, totalBytes: total))
    #expect(!LowSpacePolicy.isLow(freeBytes: total / 10, totalBytes: total))
    #expect(!LowSpacePolicy.isLow(freeBytes: Int64(0.9 * Double(gib)), totalBytes: total))
  }

  @Test("an unreadable total never raises the banner")
  func unreadableTotal() {
    #expect(!LowSpacePolicy.isLow(freeBytes: 0, totalBytes: 0))
    #expect(!LowSpacePolicy.isLow(freeBytes: 0, totalBytes: -1))
  }

  @Test("a dismissal lasts 7 days")
  func dismissalLastsSevenDays() {
    let dismissedAt: Int64 = 1_000
    let sevenDays: Int64 = 7 * 24 * 60 * 60 * 1_000
    #expect(LowSpacePolicy.isDismissed(dismissedAt: dismissedAt, now: dismissedAt + sevenDays - 1))
    #expect(!LowSpacePolicy.isDismissed(dismissedAt: dismissedAt, now: dismissedAt + sevenDays))
    #expect(!LowSpacePolicy.isDismissed(dismissedAt: nil, now: dismissedAt))
  }

  @Test("a dismissal stamped in the future, by a clock set back, does not hide the banner")
  func dismissalInTheFuture() {
    #expect(!LowSpacePolicy.isDismissed(dismissedAt: 5_000, now: 4_999))
  }

  @Test("the banner names what Nyx uses, only while low and not dismissed")
  func bannerNamesWhatNyxUses() async throws {
    // Given
    let space = FakeFreeSpace(total: 64 * gib, free: 500 << 20)
    let settings = InMemoryStorageSettings()
    let clock = FixedClock(now: 10_000_000_000)
    let repository = FakeStorageRepository()
    repository.totalsAnswer = StorageTotals(messagesBytes: 1_234, mediaBytes: 0, cacheBytes: 0)
    let banner = GetLowSpaceBannerUseCase(
      space: space, settings: settings, repository: repository, clock: clock)

    #expect(try await banner()?.nyxBytes == 1_234)

    // Dismissed: gone for 7 days, back after
    DismissLowSpaceBannerUseCase(settings: settings, clock: clock)()
    #expect(try await banner() == nil)
    clock.now += 7 * 24 * 60 * 60 * 1_000
    #expect(try await banner() != nil)

    // Room again: no banner
    space.free = 40 * gib
    #expect(try await banner() == nil)
  }

  @Test("should not read the footprint while there is room or the banner is dismissed")
  func readsNothingWithoutBanner() async throws {
    // Given - room
    let space = FakeFreeSpace(total: 64 * gib, free: 40 * gib)
    let settings = InMemoryStorageSettings()
    let repository = FakeStorageRepository()
    let banner = GetLowSpaceBannerUseCase(
      space: space, settings: settings, repository: repository, clock: FixedClock(now: 1_000))

    // When / Then
    #expect(try await banner() == nil)

    // When - low, but dismissed a moment ago
    space.free = 100
    settings.dismissedAt = 900
    #expect(try await banner() == nil)

    // Then
    #expect(repository.totalsReads == 0)
  }
}
