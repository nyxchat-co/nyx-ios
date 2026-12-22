import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAppCore

/// The update screen's state: it follows the mediator's ask, leaves for the read-only app when
/// dismissed and comes back only for a new ask, and its button opens the App Store.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct UpdateRequiredViewModelTests {
  private static let storeURL = URL(string: "https://apps.apple.com/app/id1")

  private let opened = OSAllocatedUnfairLock(initialState: [URL]())

  private func viewModel(
    _ asks: AsyncStream<UpdateRequired?>, storeURL: URL? = storeURL, opens: Bool = true
  ) -> UpdateRequiredViewModel {
    let opened = opened
    return UpdateRequiredViewModel(
      observeUpdateRequired: { asks }, storeURL: storeURL,
      openURL: { url in
        opened.withLock { $0.append(url) }
        return opens
      })
  }

  @Test("should show nothing until the mediator asks for an update")
  func quietAtFirst() {
    let (asks, _) = AsyncStream.makeStream(of: UpdateRequired?.self)

    #expect(!viewModel(asks).showsFullScreen)
  }

  @Test("should show the full screen while an update is asked for, and stop when it is not")
  func followsTheAsk() async {
    let (asks, ask) = AsyncStream.makeStream(of: UpdateRequired?.self)
    let viewModel = viewModel(asks)
    let following = Task { await viewModel.observe() }

    ask.yield(UpdateRequired(minClient: 50))
    #expect(await waitUntil { viewModel.showsFullScreen })

    ask.yield(nil)
    #expect(await waitUntil { !viewModel.showsFullScreen })
    #expect(!viewModel.notice.holdsSending)
    following.cancel()
  }

  @Test("should leave the app readable, sending held, when the screen is dismissed")
  func dismissalIsReadOnly() async {
    let (asks, ask) = AsyncStream.makeStream(of: UpdateRequired?.self)
    let viewModel = viewModel(asks)
    let following = Task { await viewModel.observe() }
    ask.yield(UpdateRequired(minClient: 50))
    #expect(await waitUntil { viewModel.showsFullScreen })

    viewModel.onDismissed()
    ask.yield(UpdateRequired(minClient: 50))
    // The same ask again has been seen once it is the stream's turn; the screen stays down
    ask.yield(UpdateRequired(minClient: 51))
    #expect(await waitUntil { viewModel.notice.required == UpdateRequired(minClient: 51) })

    #expect(!viewModel.showsFullScreen)
    #expect(viewModel.showsReadOnlyStrip)
    #expect(viewModel.notice.holdsSending)
    following.cancel()
  }

  @Test("should open the App Store page from the button")
  func buttonOpensTheStore() async {
    let (asks, _) = AsyncStream.makeStream(of: UpdateRequired?.self)
    let viewModel = viewModel(asks)

    viewModel.onUpdateClicked()

    #expect(await waitUntil { opened.withLock { $0 } == [Self.storeURL] })
  }

  @Test("should open nothing while the app has no App Store page")
  func noStorePage() {
    let (asks, _) = AsyncStream.makeStream(of: UpdateRequired?.self)
    let viewModel = viewModel(asks, storeURL: nil)

    viewModel.onUpdateClicked()

    #expect(opened.withLock { $0 }.isEmpty)
    #expect(!viewModel.offersUpdate)
  }

  @Test("should carry on when the App Store cannot be opened")
  func storeRefusesToOpen() async {
    let (asks, _) = AsyncStream.makeStream(of: UpdateRequired?.self)
    let viewModel = viewModel(asks, opens: false)

    viewModel.onUpdateClicked()

    #expect(await waitUntil { opened.withLock { $0.count } == 1 })
    #expect(!viewModel.showsFullScreen)
  }
}
