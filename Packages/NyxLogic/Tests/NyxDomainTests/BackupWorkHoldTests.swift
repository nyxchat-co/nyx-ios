import Testing

@testable import NyxDomain

/// `BackupWorkHold`. Ported from nyx-android's `BackupWorkHoldTest`.
@Suite(.timeLimit(.minutes(1)))
struct BackupWorkHoldTests {
  private let hold = BackupWorkHold()

  @Test("is active from the first holder until the last releases")
  func activeFromFirstHolderUntilLastRelease() {
    #expect(!hold.isActive)
    hold.acquire()
    hold.acquire()
    #expect(hold.isActive)
    hold.release()
    #expect(hold.isActive)
    hold.release()
    #expect(!hold.isActive)
  }

  @Test("an extra release does not go below zero")
  func extraReleaseStaysAtZero() {
    hold.release()
    hold.acquire()
    #expect(hold.isActive)
  }

  @Test("tells an observer the first hold and the last release, and nothing between")
  func tellsObserversOnlyTheChanges() async {
    var values = hold.observeIsActive().makeAsyncIterator()
    #expect(await values.next() == false)
    hold.acquire()
    #expect(await values.next() == true)
    hold.acquire()
    hold.release()
    hold.release()
    #expect(await values.next() == false)
  }

  @Test("untilIdle returns at once when nothing holds, and when the last holder releases")
  func untilIdleFollowsTheHold() async {
    await hold.untilIdle()
    hold.acquire()
    let waiting = Task { await hold.untilIdle() }
    hold.release()
    await waiting.value
    #expect(!hold.isActive)
  }
}
