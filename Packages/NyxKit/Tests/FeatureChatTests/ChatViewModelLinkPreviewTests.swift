import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// The preview of the link in the draft: nyx-android's `ChatViewModelTest` link preview cases, then
/// the cases iOS adds for what the view model owns: the debounce on `TestClock`, the cache of each
/// link per draft, what a send carries, and the branches of a job that is cancelled or fails.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelLinkPreviewTests {
  private let fixture = ChatFixture()
  private let clock = TestClock()
  private let url = "https://example.org/a"
  private let preview = LinkPreview(url: "https://example.org/a", title: "Example")

  init() {
    fixture.clock = clock
  }

  /// A loaded one-to-one chat.
  private func chat() async -> ChatViewModel {
    fixture.stubMessages([])
    return await fixture.loadedViewModel()
  }

  private func idle(_ vm: ChatViewModel) async {
    #expect(await advanceUntilIdle(vm, clock: clock))
  }

  @Test("a whistle thread never starts a link preview fetch, however long the draft waits")
  func aWhistleThreadNeverFetches() async {
    let vm = await fixture.whistleViewModel()

    vm.updateMessageInput("see \(url)")
    clock.advance(by: ChatViewModel.linkPreviewDebounce * 3)
    await idle(vm)

    #expect(fixture.buildLinkPreview.calls.isEmpty)
    #expect(vm.state.linkPreviewDraft == nil)
    #expect(clock.sleeperCount == 0)
  }

  @Test("a chat builds the preview of a link once typing pauses, and a removed link drops it")
  func aChatBuildsThePreviewOncePauses() async {
    fixture.buildLinkPreview.stub(preview)
    let vm = await chat()

    vm.updateMessageInput("see \(url)")
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: ChatViewModel.linkPreviewDebounce - .milliseconds(1))
    await Task.yield()
    #expect(fixture.buildLinkPreview.calls.isEmpty)
    clock.advance(by: .milliseconds(1))
    await idle(vm)

    #expect(fixture.buildLinkPreview.calls == [.init(url: url, isWhistle: false)])
    #expect(vm.state.linkPreviewDraft == .ready(url: url, preview: preview))

    vm.updateMessageInput("see nothing")
    #expect(vm.state.linkPreviewDraft == nil)
  }

  @Test("a dismissed preview stays dismissed while its link stays in the draft")
  func aDismissedPreviewStaysDismissed() async {
    fixture.buildLinkPreview.stub(preview)
    let vm = await chat()
    vm.updateMessageInput("see \(url)")
    await idle(vm)

    vm.dismissLinkPreview()
    vm.updateMessageInput("see \(url) now")
    await idle(vm)

    #expect(vm.state.linkPreviewDraft == .dismissed(url: url))
    #expect(vm.state.composerLinkPreview == nil)
    #expect(fixture.buildLinkPreview.calls.count == 1)
  }

  @Test(
    "a link is loaded once per draft: another link first and back again does not fetch it twice")
  func aLinkIsLoadedOncePerDraft() async {
    fixture.buildLinkPreview.stub(preview)
    let vm = await chat()
    let other = "https://other.example/b"
    vm.updateMessageInput("see \(url)")
    await idle(vm)

    vm.updateMessageInput("see \(url) and more")
    await idle(vm)
    #expect(fixture.buildLinkPreview.calls.count == 1)
    vm.updateMessageInput("\(other) \(url)")
    await idle(vm)
    #expect(fixture.buildLinkPreview.calls.map(\.url) == [url, other])
    vm.updateMessageInput("see \(url)")

    #expect(vm.state.linkPreviewDraft == .ready(url: url, preview: preview))
    await idle(vm)
    #expect(fixture.buildLinkPreview.calls.count == 2)
  }

  @Test("a link that leaves the draft takes its state with it, and typed again it is loaded again")
  func aLinkThatLeavesTakesItsState() async {
    fixture.buildLinkPreview.stub(preview)
    let vm = await chat()
    vm.updateMessageInput("see \(url)")
    await idle(vm)

    vm.updateMessageInput("no link")
    #expect(vm.state.linkPreviewDraft == nil)
    vm.updateMessageInput("see \(url)")
    await idle(vm)

    #expect(fixture.buildLinkPreview.calls.count == 2)
  }

  @Test("a miss is remembered too, and shows nothing")
  func aMissIsRemembered() async {
    let vm = await chat()
    vm.updateMessageInput("see \(url)")
    await idle(vm)
    #expect(vm.state.linkPreviewDraft == nil)

    vm.updateMessageInput("see \(url) again")
    await idle(vm)

    #expect(vm.state.linkPreviewDraft == nil)
    #expect(fixture.buildLinkPreview.calls.count == 1)
  }

  @Test("a link that leaves the draft cancels its load")
  func aLinkThatLeavesCancelsItsLoad() async {
    let gate = AsyncGate()
    fixture.buildLinkPreview.stub(answer: { _ in
      await gate.wait()
      return LinkPreview(url: "https://example.org/a", title: "Late")
    })
    let vm = await chat()
    vm.updateMessageInput("see \(url)")
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: ChatViewModel.linkPreviewDebounce)
    #expect(await waitUntil { vm.state.linkPreviewDraft == .loading(url: url) })

    vm.updateMessageInput("gone")
    gate.open()
    await idle(vm)

    #expect(vm.state.linkPreviewDraft == nil)
  }

  @Test("a link typed over before the debounce ends is never fetched")
  func aLinkTypedOverIsNeverFetched() async {
    fixture.buildLinkPreview.stub(preview)
    let vm = await chat()
    vm.updateMessageInput("see \(url)")
    #expect(await clock.waitForSleepers(1))

    vm.updateMessageInput("see nothing")
    clock.advance(by: ChatViewModel.linkPreviewDebounce * 2)
    await idle(vm)

    #expect(fixture.buildLinkPreview.calls.isEmpty)
  }

  @Test("a failed build is a miss that is logged by type, never by address")
  func aFailedBuildIsAMiss() async {
    fixture.buildLinkPreview.stub(throwing: TestFailure("https://example.org/a leaked"))
    let vm = await chat()

    vm.updateMessageInput("see \(url)")
    await idle(vm)

    #expect(vm.state.linkPreviewDraft == nil)
    #expect(fixture.errorHandler.errors.isEmpty)
    let lines = fixture.logSink.messages(at: .warning)
    #expect(lines.contains { $0.contains("Link preview failed") })
    #expect(!fixture.logSink.messages.contains { $0.contains("example.org") })
  }

  @Test("the first https link is the one that is followed, and a plain http link is none")
  func theFirstHttpsLinkIsFollowed() async {
    fixture.buildLinkPreview.stub(preview)
    let vm = await chat()

    vm.updateMessageInput("old http://example.org/x and \(url) and https://other.org")
    await idle(vm)
    #expect(fixture.buildLinkPreview.calls.map(\.url) == [url])

    vm.updateMessageInput("just http://example.org/x")
    await idle(vm)
    #expect(vm.state.linkPreviewDraft == nil)
  }

  @Test("before the conversation has loaded nothing is fetched")
  func beforeTheConversationLoads() async {
    fixture.buildLinkPreview.stub(preview)
    let vm = fixture.makeViewModel()

    vm.updateMessageInput("see \(url)")
    clock.advance(by: ChatViewModel.linkPreviewDebounce * 2)
    await Task.yield()

    #expect(fixture.buildLinkPreview.calls.isEmpty)
    #expect(vm.state.linkPreviewDraft == nil)
  }

  @Test("a send carries the preview while its link is in the text, and clears the draft's")
  func aSendCarriesThePreview() async {
    fixture.buildLinkPreview.stub(preview)
    let vm = await chat()
    vm.updateMessageInput("see \(url)")
    await idle(vm)

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm, clock: clock))

    #expect(fixture.sendMessage.calls.count == 1)
    #expect(fixture.sendMessage.calls.first?.linkPreview == preview)
    #expect(vm.state.linkPreviewDraft == nil)
    // The cache went with the send: the same link in the next draft is loaded again
    vm.updateMessageInput("see \(url)")
    await idle(vm)
    #expect(fixture.buildLinkPreview.calls.count == 2)
  }

  @Test("a preview that is dismissed is not sent")
  func aDismissedPreviewIsNotSent() async {
    fixture.buildLinkPreview.stub(preview)
    let vm = await chat()
    vm.updateMessageInput("see \(url)")
    await idle(vm)
    vm.dismissLinkPreview()

    vm.sendMessage()
    #expect(await advanceUntilIdle(vm, clock: clock))

    #expect(fixture.sendMessage.calls.first?.linkPreview == nil)
  }

  @Test("dismissing with no preview does nothing")
  func dismissingNothing() async {
    let vm = await chat()

    vm.dismissLinkPreview()

    #expect(vm.state.linkPreviewDraft == nil)
  }
}

/// A gate a stubbed answer waits at until a test opens it.
private final class AsyncGate: @unchecked Sendable {
  private let lock = NSLock()
  private var opened = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    await withCheckedContinuation { continuation in
      let resume = lock.withLock { () -> Bool in
        if !opened { waiters.append(continuation) }
        return opened
      }
      if resume { continuation.resume() }
    }
  }

  func open() {
    let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
      opened = true
      defer { waiters = [] }
      return waiters
    }
    for waiter in pending { waiter.resume() }
  }
}
