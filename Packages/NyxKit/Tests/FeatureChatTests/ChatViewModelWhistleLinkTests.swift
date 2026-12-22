import Foundation
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureChat

/// What a chat shows of a whistle's link (`docs/protocols/whistles.md`, "Transport: one socket over
/// Tor per whistle"): a whistle on screen pins its link and unpins it when it goes, the banner says
/// that Tor is not ready while it is not, and a chat that is no whistle touches the link at all.
/// Mirrors nyx-android's `WhistleThreadLinkUseCaseTest` and the banner cases of
/// `ChatViewModelTest`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelWhistleLinkTests {
  private let fixture = ChatFixture()
  private let clock = TestClock()
  private let conversationId = ChatFixture.conversationId

  init() {
    fixture.clock = clock
  }

  /// A whistle on screen whose link waits for Tor from `since`, with the wait read by the view model.
  private func waiting(since: ContinuousClock.Instant = .now) async -> ChatViewModel {
    fixture.whistleTransport.holdStreamsOpen()
    let vm = await fixture.whistleViewModel()
    #expect(await waitUntil { fixture.whistleTransport.calls.contains(.pin(conversationId)) })
    fixture.whistleTransport.set(.waitingForTor(since: since), for: conversationId)
    #expect(await waitUntil { vm.state.isWhistleWaitingForTor })
    return vm
  }

  @Test("a whistle on screen pins its link, and leaving the screen unpins it")
  func pinsWhileOnScreen() async {
    fixture.whistleTransport.holdStreamsOpen()
    let vm = await fixture.whistleViewModel()

    #expect(await waitUntil { fixture.whistleTransport.calls.contains(.pin(conversationId)) })
    #expect(!fixture.whistleTransport.calls.contains(.unpin(conversationId)))

    vm.clear()

    #expect(await waitUntil { fixture.whistleTransport.calls.contains(.unpin(conversationId)) })
  }

  @Test("a chat that is no whistle pins nothing and asks the transport nothing")
  func directChatTouchesNoLink() async {
    let vm = await fixture.loadedViewModel()

    #expect(!vm.state.isWhistle)
    #expect(fixture.whistleTransport.calls.isEmpty)
    #expect(!vm.state.isWhistleWaitingForTor)
  }

  @Test("the banner says Tor is not ready while the link waits for it, and clears when it is up")
  func bannerFollowsTheLink() async {
    fixture.whistleTransport.holdStreamsOpen()
    let vm = await fixture.whistleViewModel()
    #expect(await waitUntil { fixture.whistleTransport.calls.contains(.pin(conversationId)) })

    fixture.whistleTransport.set(.waitingForTor(since: .now), for: conversationId)
    #expect(await waitUntil { vm.state.isWhistleWaitingForTor })
    #expect(ChatStatusBannerContent(state: vm.state) == .whistleWaitingForTor)
    #expect(
      ChatStatusBannerContent.whistleWaitingForTor.messageKey == .whistlesWaitingForTorBanner)
    #expect(!ChatStatusBannerContent.whistleWaitingForTor.isError)

    fixture.whistleTransport.set(.connecting, for: conversationId)
    #expect(await waitUntil { !vm.state.isWhistleWaitingForTor })
    #expect(ChatStatusBannerContent(state: vm.state) == nil)

    fixture.whistleTransport.set(.waitingForTor(since: .now), for: conversationId)
    #expect(await waitUntil { vm.state.isWhistleWaitingForTor })
    fixture.whistleTransport.set(.authenticated, for: conversationId)
    #expect(await waitUntil { !vm.state.isWhistleWaitingForTor })
  }

  @Test("a wait for Tor turns stalled after three minutes, and not before")
  func waitTurnsStalled() async {
    let vm = await waiting()
    #expect(await clock.waitForSleepers(1))

    #expect(!vm.state.isWhistleTorStalled)
    #expect(ChatStatusBannerContent(state: vm.state) == .whistleWaitingForTor)

    clock.advance(by: .seconds(170))
    #expect(!vm.state.isWhistleTorStalled)

    clock.advance(by: .seconds(11))
    #expect(await waitUntil { vm.state.isWhistleTorStalled })
    #expect(ChatStatusBannerContent(state: vm.state) == .whistleTorStalled)
  }

  @Test("a thread opened after a long wait is stalled at once")
  func longWaitIsStalledAtOnce() async {
    let vm = await waiting(since: .now - .seconds(200))

    #expect(await waitUntil { vm.state.isWhistleTorStalled })
    #expect(clock.sleeperCount == 0)
  }

  @Test("a wait that ends before the time never turns stalled")
  func endedWaitNeverStalls() async {
    let vm = await waiting()
    #expect(await clock.waitForSleepers(1))

    fixture.whistleTransport.set(.connecting, for: conversationId)
    #expect(await waitUntil { !vm.state.isWhistleWaitingForTor })
    clock.advance(by: .seconds(400))

    #expect(!vm.state.isWhistleTorStalled)
    #expect(ChatStatusBannerContent(state: vm.state) == nil)
  }

  @Test("a new wait for Tor starts its three minutes again")
  func newWaitStartsAgain() async {
    let vm = await waiting()
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(100))
    fixture.whistleTransport.set(.connecting, for: conversationId)
    #expect(await waitUntil { !vm.state.isWhistleWaitingForTor })

    fixture.whistleTransport.set(.waitingForTor(since: .now), for: conversationId)
    #expect(await waitUntil { vm.state.isWhistleWaitingForTor })
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(100))
    #expect(!vm.state.isWhistleTorStalled, "the first wait's timer did not carry over")

    clock.advance(by: .seconds(81))
    #expect(await waitUntil { vm.state.isWhistleTorStalled })
  }

  @Test("only the stalled wait offers the Tor settings, in the neutral tone")
  func stalledWaitOffersTheSettings() {
    #expect(ChatStatusBannerContent.whistleTorStalled.offersTorSettings)
    #expect(!ChatStatusBannerContent.whistleWaitingForTor.offersTorSettings)
    #expect(ChatStatusBannerContent.whistleTorStalled.messageKey == .whistlesWaitingForTorBanner)
    #expect(!ChatStatusBannerContent.whistleTorStalled.isError)
  }

  @Test("a closed whistle that waited long shows its closed banner and offers nothing")
  func closedWinsOverTheStall() {
    let banner = ChatStatusBannerContent(
      isWhistlePending: false, isWhistleClosed: true, isGroupLeft: false,
      isWhistleWaitingForTor: true, isWhistleTorStalled: true)

    #expect(banner == .whistleClosed)
    #expect(banner?.offersTorSettings == false)
  }

  @Test("the banner hands its slot the settings action only for a stalled wait, and it opens them")
  func bannerActionOpensTheSettings() {
    var drawn: [ChatStatusBannerAction?] = []
    var opened = 0
    func body(of content: ChatStatusBannerContent) {
      _ =
        ChatStatusBanner(
          content: content,
          banner: { _, _, action in
            drawn.append(action)
            return AnyView(EmptyView())
          }, onOpenTorSettings: { opened += 1 }
        ).body
    }

    body(of: .whistleWaitingForTor)
    body(of: .whistleTorStalled)

    #expect(drawn.count == 2)
    #expect(drawn[0] == nil)
    #expect(drawn[1]?.label == L10n.string(.torBannerAction))
    drawn[1]?.onClick()
    #expect(opened == 1)
  }

  @Test("a closed whistle shows its closed banner, not the wait for Tor")
  func closedWinsOverTheWait() {
    let banner = ChatStatusBannerContent(
      isWhistlePending: false, isWhistleClosed: true, isGroupLeft: false,
      isWhistleWaitingForTor: true)

    #expect(banner == .whistleClosed)
  }

  @Test("the wait for Tor comes before the plain wait for the organisation")
  func torWaitComesBeforePending() {
    let banner = ChatStatusBannerContent(
      isWhistlePending: true, isWhistleClosed: false, isGroupLeft: false,
      isWhistleWaitingForTor: true)

    #expect(banner == .whistleWaitingForTor)
  }

  @Test("a busy organisation comes before the wait for Tor and says when it is tried again")
  func busyComesBeforeTheWaits() {
    let banner = ChatStatusBannerContent(
      isWhistlePending: true, isWhistleClosed: false, isGroupLeft: false,
      isWhistleWaitingForTor: true, whistleBusyRetryAt: 1_700_000_000_000)

    #expect(banner == .whistleBusy(retryAt: 1_700_000_000_000))
    #expect(banner?.messageKey == .whistlesBusyBanner)
    #expect(banner?.offersTorSettings == false)
  }
}
