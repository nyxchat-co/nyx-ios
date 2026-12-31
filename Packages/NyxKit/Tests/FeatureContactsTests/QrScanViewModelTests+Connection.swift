import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import FeatureContacts

/// A scan's flow while the socket still connects.
extension QrScanViewModelTests {
  // MARK: The wait for the connection

  /// A link confirmed before the socket is up, its flow waiting for it.
  private func addedLinkWhileConnecting(codeRelay: (any CodeRelay)? = nil) async
    -> QrScanViewModel
  {
    fixture.stubScanReady()
    fixture.socket.connected = false
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub { $0.sendAuthMessage = { _, _ in .success("auth-id") } }
    let viewModel = await fixture.appearedViewModel(codeRelay: codeRelay)
    await fixture.offerLink(shows: "Bojana", in: viewModel)
    fixture.wallClock.advance(by: .milliseconds(InviteLinkConfirmation.addDebounceMs))
    viewModel.onLinkConfirmed("Bojana")
    #expect(await fixture.connectionWait.isWaiting())
    return viewModel
  }

  @Test("a link added while the socket still connects ends at the invite modal")
  func linkAddedWhileConnecting() async {
    let viewModel = await addedLinkWhileConnecting()
    #expect(viewModel.state.isConnecting)

    fixture.connectionWait.clock.advance(by: .seconds(3))
    fixture.socket.connected = true
    await fixture.settle(viewModel)

    #expect(viewModel.state.showInviteModal)
    #expect(!viewModel.state.isConnecting)
    #expect(viewModel.state.error == nil)
    #expect(fixture.sentAuths.count == 1)
  }

  @Test(
    "a socket that never comes up says which it is, and the link is asked about again",
    arguments: [
      (NetworkStatus.noConnection, QrScanError.noInternet),
      (NetworkStatus.connected, QrScanError.noConnection),
      (NetworkStatus.poorConnection, QrScanError.noConnection),
    ])
  func linkSurvivesAFailedWait(status: NetworkStatus, error: QrScanError) async {
    fixture.connectionWait.network.setStatus(status)
    let viewModel = await addedLinkWhileConnecting()

    fixture.connectionWait.clock.advance(by: AppConstants.WebSocket.sendWaitForAuth)
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == error)
    #expect(fixture.sentAuths.isEmpty)
    #expect(await waitUntil { fixture.linkConfirmation.link == LinkConfirm(name: "Bojana") })

    // Add again, without opening the link again, and sooner than a scan's cooldown
    fixture.socket.connected = true
    fixture.wallClock.advance(by: .milliseconds(InviteLinkConfirmation.addDebounceMs))
    viewModel.onLinkConfirmed("Bojana")
    await fixture.settle(viewModel)

    #expect(viewModel.state.showInviteModal)
    #expect(fixture.sentAuths.count == 1)
  }

  @Test("a second tap while a flow waits does nothing")
  func secondTapWhileWaiting() async {
    let viewModel = await addedLinkWhileConnecting()
    let other = QrScanFixture.scannedQr.replacingOccurrences(of: "Bojana", with: "Mallory")
    await fixture.offerLink(other, shows: "Mallory", in: viewModel)
    fixture.wallClock.advance(by: .seconds(5))

    viewModel.onLinkConfirmed("Mallory")

    #expect(fixture.linkConfirmation.link == LinkConfirm(name: "Mallory"))
    #expect(fixture.validateConnectionCode.calls == [QrScanFixture.scannedQr])
  }

  @Test("leaving the Scan tab ends a camera scan's wait and sends nothing")
  func leavingTheTabEndsTheWait() async {
    fixture.stubScanReady()
    fixture.socket.connected = false
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    let viewModel = await fixture.appearedViewModel()
    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    #expect(await fixture.connectionWait.isWaiting())

    viewModel.onScanScreenClosed()
    await fixture.settle(viewModel)
    fixture.socket.connected = true

    #expect(!viewModel.state.isConnecting)
    #expect(viewModel.state.error == nil)
    #expect(fixture.sentAuths.isEmpty)
  }

  @Test("the Scan tab going away leaves a link's wait running")
  func leavingTheTabKeepsALinksWait() async {
    let viewModel = await addedLinkWhileConnecting()

    viewModel.onScanScreenClosed()
    fixture.socket.connected = true
    await fixture.settle(viewModel)

    #expect(fixture.sentAuths.count == 1)
  }

  @Test(
    "a lock that ends a link's wait puts the link back, and only a new Add goes on",
    arguments: [false, true])
  func lockPutsTheLinkBack(linked: Bool) async {
    let relay = ScriptedCodeRelay(isLinked: linked, answer: .taken)
    let viewModel = await addedLinkWhileConnecting(codeRelay: relay)

    fixture.connectionWait.locked.value = true
    await fixture.settle(viewModel)

    #expect(!viewModel.state.isConnecting)
    #expect(viewModel.state.error == nil)
    #expect(await waitUntil { fixture.linkConfirmation.link == LinkConfirm(name: "Bojana") })

    // Unlocked and connected again, nothing goes on by itself
    fixture.connectionWait.locked.value = false
    fixture.socket.connected = true
    await fixture.settle(viewModel)
    #expect(fixture.sentAuths.isEmpty)
    #expect(relay.scanned.isEmpty)

    fixture.wallClock.advance(by: .milliseconds(InviteLinkConfirmation.addDebounceMs))
    viewModel.onLinkConfirmed("Bojana")
    await fixture.settle(viewModel)

    #expect(fixture.sentAuths.count == (linked ? 0 : 1))
    #expect(relay.scanned == (linked ? [QrScanFixture.scannedQr] : []))
  }
}
