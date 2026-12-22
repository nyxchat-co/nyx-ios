import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// A new device that waits on a main device that went quiet.
@Suite(.timeLimit(.minutes(1)))
struct JoinProgressTests {
  private let clock = TestClock()

  private func progress() -> JoinProgress { JoinProgress(sleeper: clock) }

  @Test("a join whose main device went quiet fails")
  func quietMainDevice() async {
    let progress = progress()
    progress.set(.paired)
    #expect(await clock.waitForSleepers(1))

    clock.advance(by: LinkCodec.joinStall)

    #expect(await waitUntil { progress.step == .failed })
  }

  @Test("a snapshot that keeps arriving is not cut off, and one that stops is")
  func steadyChunks() async {
    let progress = progress()
    for _ in 0..<10 {
      progress.set(.receiving)
      #expect(await clock.waitForSleepers(1))
      clock.advance(by: LinkCodec.joinStall - .seconds(10))
    }
    #expect(progress.step == .receiving)

    clock.advance(by: .seconds(20))

    #expect(await waitUntil { progress.step == .failed })
  }

  @Test("a code on show and a finished join have no clock")
  func noClock() async {
    let progress = progress()
    progress.set(.showingCode)
    progress.set(.done)

    #expect(clock.sleepRequestCount == 0)
    #expect(progress.step == .done)
  }

  @Test("a join that ended takes no later step but a new start, and a step is taken from its own")
  func endedJoinStaysEnded() async {
    let progress = progress()
    progress.set(.importing)
    #expect(progress.advance(from: .importing, to: .failed))

    progress.set(.minting)
    #expect(progress.step == .failed)
    #expect(!progress.advance(from: .importing, to: .minting))
    #expect(progress.step == .failed)

    progress.set(.showingCode)
    #expect(progress.step == .showingCode)
  }
}
