import NyxTestSupport
import Testing
import os

@testable import NyxData

/// `TransferForegroundHold`: the iOS side of nyx-android's `TransferForeground`, which has no test
/// of its own on Android (a foreground service). Each behaviour is the class's doc.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TransferForegroundHoldTests {
  @MainActor
  private final class Keeper: ForegroundKeeping {
    var idleTimerDisabled = false
    var idleTimerChanges: [Bool] = []
    var begun = 0
    var ended: [Int] = []
    var refuse = false
    var expiration: (@MainActor () -> Void)?

    func setIdleTimerDisabled(_ disabled: Bool) {
      idleTimerDisabled = disabled
      idleTimerChanges.append(disabled)
    }

    func beginBackgroundTask(expiration: @escaping @MainActor () -> Void) -> Int? {
      if refuse { return nil }
      begun += 1
      self.expiration = expiration
      return begun
    }

    func endBackgroundTask(_ task: Int) {
      ended.append(task)
    }
  }

  private let keeper = Keeper()
  private let sink = RecordingLogSink()
  private var hold: TransferForegroundHold {
    TransferForegroundHold(keeper: keeper, log: sink.log(.backup))
  }

  @Test("the first hold keeps the screen on and takes a background task")
  func firstHoldKeepsTheScreenOn() async {
    let hold = hold

    hold.start(sending: true, onExpiry: {})

    #expect(await waitUntil { keeper.idleTimerDisabled && keeper.begun == 1 })
  }

  @Test("the last stop lets the screen lock and ends the task, and an earlier stop does neither")
  func lastStopReleases() async {
    let hold = hold
    hold.start(sending: true, onExpiry: {})
    hold.start(sending: false, onExpiry: {})
    await waitUntil { keeper.begun == 1 }

    hold.stop()
    await Task.yield()
    #expect(keeper.idleTimerDisabled)
    #expect(keeper.ended.isEmpty)

    hold.stop()
    #expect(await waitUntil { !keeper.idleTimerDisabled && keeper.ended == [1] })
    #expect(hold.openHolds == 0)
  }

  @Test("a start and a stop in a row leave the keeper as it was, with no task left over")
  func startThenStopLeavesNothing() async {
    let hold = hold

    hold.start(sending: true, onExpiry: {})
    hold.stop()

    #expect(await waitUntil { !keeper.idleTimerDisabled && keeper.begun == keeper.ended.count })
  }

  @Test("an extra stop does nothing")
  func extraStopDoesNothing() async {
    let hold = hold

    hold.stop()
    hold.start(sending: true, onExpiry: {})

    #expect(await waitUntil { keeper.idleTimerDisabled })
    #expect(hold.openHolds == 1)
  }

  @Test(
    "when the system takes the background time back, every open hold's expiry runs and the holds close"
  )
  func expiryCancelsTheWork() async {
    let hold = hold
    let expired = OSAllocatedUnfairLock(initialState: [String]())
    hold.start(sending: true, onExpiry: { expired.withLock { $0.append("session") } })
    hold.start(sending: false, onExpiry: { expired.withLock { $0.append("backup") } })
    await waitUntil { keeper.expiration != nil }

    keeper.expiration?()

    #expect(expired.withLock { $0 }.sorted() == ["backup", "session"])
    #expect(hold.openHolds == 0)
    #expect(await waitUntil { !keeper.idleTimerDisabled })
    #expect(keeper.ended == [1])
  }

  @Test("a stop after the expiry finds nothing to release and takes no later hold")
  func stopAfterExpiry() async {
    let hold = hold
    hold.start(sending: true, onExpiry: {})
    await waitUntil { keeper.expiration != nil }
    keeper.expiration?()

    hold.stop()

    #expect(hold.openHolds == 0)
  }

  @Test("a refused background task is logged and the screen is still kept on")
  func refusedTaskIsLogged() async {
    keeper.refuse = true
    let hold = hold

    hold.start(sending: true, onExpiry: {})

    #expect(await waitUntil { keeper.idleTimerDisabled })
    #expect(await waitUntil { sink.messages == ["No background time granted"] })
  }
}
