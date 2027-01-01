import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureLock
@testable import NyxAppCore
@testable import NyxData

/// The hidden chats' wiring in the container: the open hidden list and the count of wrong secret
/// codes are what the app lock drops, and the list's reveal is process memory the container owns
/// once.
@MainActor
@Suite("HiddenWiring")
struct HiddenWiringTests {
  private let harness: ContainerHarness

  init() throws {
    harness = try ContainerHarness()
  }

  private var container: AppContainer { harness.container }

  @Test("should end the open hidden list at the app lock")
  func lockConceals() {
    container.hiddenReveal.reveal()
    let cleanups = container.appLockCleanups.compactMap { $0 as? HiddenReveal }
    #expect(cleanups.count == 1 && cleanups[0] === container.hiddenReveal)

    for cleanup in container.appLockCleanups { try? cleanup.onLocked() }

    #expect(!container.hiddenReveal.isRevealed)
  }

  @Test("should hand every screen the same reveal, so one conceal closes them all")
  func oneReveal() {
    #expect(container.hiddenReveal === container.hiddenReveal)
  }

  @Test("should have the count of wrong secret codes among the lock's cleanups, once")
  func guessBudgetIsCleanedAtLock() {
    let repository = container.session().hiddenCodeRepository
    let cleanups = container.appLockCleanups.compactMap { $0 as? HiddenCodeRepositoryImpl }

    #expect(cleanups.count == 1 && cleanups[0] === repository)
  }

  @Test("should have the delivered receipt queue among the lock's cleanups, once")
  func receiptQueueIsEmptiedAtLock() {
    let queue = container.deliveredReceipts
    let cleanups = container.appLockCleanups.compactMap { $0 as? DeliveredReceiptBatcher }

    #expect(cleanups.count == 1 && cleanups[0] === queue)
    #expect(container.deliveredReceipts === queue, "The disconnect and the hold share it")
  }

  @Test("should have what a linked device holds of its chats among the lock's cleanups, once each")
  func linkedChatsAreCleanedAtLock() {
    let session = container.session()
    let held: [any AppLockCleanup & AnyObject] = [
      session.introductions, session.rootRequests, session.staleListRelay,
    ]

    for one in held {
      #expect(
        container.appLockCleanups.filter { ($0 as AnyObject) === one }.count == 1,
        "\(type(of: one))")
    }
  }

  @Test("should hand the app lock observer the receipt queue it flushes when the time is up")
  func observerFlushesTheReceiptQueue() throws {
    let queue = container.deliveredReceipts
    let observed = try #require(container.appLockObserver.receipts as? DeliveredReceiptBatcher)

    #expect(observed === queue)
  }
}
