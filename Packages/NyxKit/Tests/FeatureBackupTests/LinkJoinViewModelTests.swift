import CoreGraphics
import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import FeatureBackup

/// nyx-android's `LinkJoinViewModelTest`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LinkJoinViewModelTests {
  private let join = CountingJoin()
  private let setup = FakeSetupCompletion()
  private let progress = JoinProgress()
  private let clock = TestClock()
  private let viewModel: LinkJoinViewModel

  init() {
    viewModel = LinkJoinViewModel(
      join: join, progress: progress, qrRenderer: NoQrRenderer(), setupCompletion: setup,
      flow: RestoreFlowStore(), prepare: {}, sleeper: clock)
  }

  @Test("each refusal the main device tells has a message of its own on the joining device")
  func refusalMessages() {
    let keys = LinkRefusal.told.map { LinkJoinScreen.message(of: $0) }

    #expect(Set(keys.map(\.rawValue)).count == LinkRefusal.told.count)
    #expect(LinkRefusal.allCases.allSatisfy { LinkRefusal(wireName: $0.wireName) == $0 })
  }

  @Test("the session opens before the first code and only once across a retry")
  func sessionOpensOnce() async {
    setup.onCall = { [join] in #expect(join.shown == 0) }
    viewModel.start()
    #expect(await waitUntil { join.shown == 1 })

    viewModel.showCode()
    #expect(await waitUntil { join.shown == 2 })

    #expect(setup.callCount == 1)
  }

  @Test("a code still on show is made anew before it lapses, and one that was scanned is not")
  func codeIsRenewed() async {
    join.code = "code"
    progress.set(.showingCode)
    viewModel.start()
    #expect(await waitUntil { join.shown == 1 })
    #expect(await clock.waitForSleepers(1, timeout: .seconds(2)))

    clock.advance(by: LinkCodec.renew)
    #expect(await waitUntil { join.shown == 2 })

    progress.set(.paired)
    #expect(await clock.waitForSleepers(1, timeout: .seconds(2)))
    clock.advance(by: LinkCodec.renew)
    try? await Task.sleep(for: .milliseconds(100))
    #expect(join.shown == 2)
  }

  @Test("Cancel closes the session once, and the next code opens it again")
  func cancelClosesTheSession() async {
    viewModel.start()
    #expect(await waitUntil { join.shown == 1 })

    viewModel.onCancelClicked()
    viewModel.onCancelClicked()
    #expect(await waitUntil { setup.abandonedCount == 1 })
    #expect(await advanceUntilIdle(viewModel, parkedJobs: 1))
    #expect(setup.abandonedCount == 1)

    viewModel.showCode()
    #expect(await waitUntil { join.shown == 2 })
    #expect(setup.callCount == 2)
  }
}

private final class CountingJoin: JoinFlow {
  private let count = OSAllocatedUnfairLock(initialState: 0)

  var shown: Int { count.withLock { $0 } }
  var code: String? {
    get { text.withLock { $0 } }
    set { text.withLock { $0 = newValue } }
  }
  private let text = OSAllocatedUnfairLock<String?>(initialState: nil)

  func showCode() async -> String? {
    count.withLock { $0 += 1 }
    return code
  }

  func cancel() async {}
}

private struct NoQrRenderer: QrCodeRenderer {
  struct Failure: Error {}

  func render(content: String, sizePixels: Int) throws -> CGImage { throw Failure() }
}
