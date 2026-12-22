import Foundation
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import FeatureContacts
@testable import NyxDomain

/// The tests of `QrScanViewModelTests` on invite links and images.
extension QrScanViewModelTests {
  // MARK: Invite links and images

  @Test("a waiting link asks Add name and sends nothing")
  func waitingLinkAsksAddName() async {
    fixture.stubScanReady()
    let viewModel = await fixture.appearedViewModel()

    await fixture.offerLink(shows: "Bojana", in: viewModel)
    await fixture.settle(viewModel)

    #expect(fixture.linkConfirmation.link == LinkConfirm(name: "Bojana"))
    #expect(fixture.sentAuths.isEmpty)
    #expect(fixture.generatedDids.isEmpty)
  }

  @Test("confirming a link makes the calls a scan makes")
  func confirmingALinkMakesTheCallsAScanMakes() async {
    fixture.stubScanReady()
    fixture.socket.connected = false
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    let viewModel = await fixture.appearedViewModel()
    await fixture.offerLink(shows: "Bojana", in: viewModel)
    fixture.wallClock.advance(by: .milliseconds(InviteLinkConfirmation.addDebounceMs))

    viewModel.onLinkConfirmed("Bojana")
    await fixture.settle(viewModel)

    #expect(fixture.validateConnectionCode.calls == [QrScanFixture.scannedQr])
    #expect(
      fixture.generatedDids == [
        .generateDID(
          serviceEndpoint: QrScanFixture.mediatorOrigin, routingKeys: [QrScanFixture.mediatorDid])
      ])
    #expect(viewModel.state.myDidForContact == QrScanFixture.myPairwiseDid)
    #expect(fixture.linkConfirmation.link == nil)
    #expect(fixture.pendingInvites.claim(expected: QrScanFixture.scannedQr) == nil)
  }

  @Test("a tap on Add within 500 ms of the offer is ignored, one after it goes")
  func addDebounce() async {
    fixture.stubScanReady()
    fixture.socket.connected = false
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    let viewModel = await fixture.appearedViewModel()
    await fixture.offerLink(shows: "Bojana", in: viewModel)

    fixture.wallClock.advance(by: .milliseconds(InviteLinkConfirmation.addDebounceMs - 1))
    viewModel.onLinkConfirmed("Bojana")

    #expect(fixture.linkConfirmation.link == LinkConfirm(name: "Bojana"))
    #expect(fixture.validateConnectionCode.calls.isEmpty)

    fixture.wallClock.advance(by: .milliseconds(1))
    viewModel.onLinkConfirmed("Bojana")
    await fixture.settle(viewModel)

    #expect(fixture.validateConnectionCode.calls == [QrScanFixture.scannedQr])
  }

  @Test("an offer swapped before Add sends nothing and shows the new name")
  func offerSwappedBeforeAdd() async {
    fixture.stubScanReady()
    let viewModel = await fixture.appearedViewModel()
    await fixture.offerLink(shows: "Bojana", in: viewModel)
    fixture.wallClock.advance(by: .seconds(1))
    await fixture.offerLink(
      QrScanFixture.scannedQr.replacingOccurrences(of: "Bojana", with: "Mallory"),
      shows: "Mallory", in: viewModel)

    // The tap was meant for the name that was on screen before
    fixture.wallClock.advance(by: .seconds(1))
    viewModel.onLinkConfirmed("Bojana")

    #expect(fixture.linkConfirmation.link == LinkConfirm(name: "Mallory"))
    #expect(fixture.validateConnectionCode.calls.isEmpty)
    #expect(fixture.sentAuths.isEmpty)

    // A tap right after the swap, on the new name, is also too early
    await fixture.offerLink(shows: "Bojana", in: viewModel)
    viewModel.onLinkConfirmed("Bojana")
    #expect(fixture.validateConnectionCode.calls.isEmpty)
  }

  @Test("a camera code while the link confirmation is up starts no flow")
  func cameraCodeWhileLinkConfirmationIsUp() async {
    fixture.stubScanReady()
    let viewModel = await fixture.appearedViewModel()
    await fixture.offerLink(shows: "Bojana", in: viewModel)

    viewModel.onQrCodeScanned(
      #"{"did":"did:peer:2.EzOther","nonce":"1","name":"Other"}"#, intake: .camera)
    await fixture.settle(viewModel)

    #expect(fixture.validateConnectionCode.calls.isEmpty)
    #expect(fixture.linkConfirmation.link == LinkConfirm(name: "Bojana"))
  }

  @Test("the link name is sanitized")
  func linkNameIsSanitized() async {
    fixture.stubScanReady()
    let viewModel = await fixture.appearedViewModel()

    await fixture.offerLink(
      QrScanFixture.scannedQr.replacingOccurrences(of: "Bojana", with: "\u{202E}Boj\\u0000ana  X"),
      shows: "Bojana X", in: viewModel)

    #expect(fixture.linkConfirmation.link == LinkConfirm(name: "Bojana X"))
  }

  @Test("dismissing a link empties the store and sends nothing")
  func dismissingALink() async {
    fixture.stubScanReady()
    let viewModel = await fixture.appearedViewModel()
    await fixture.offerLink(shows: "Bojana", in: viewModel)

    fixture.linkConfirmation.dismiss()
    await fixture.settle(viewModel)

    #expect(fixture.linkConfirmation.link == nil)
    #expect(fixture.pendingInvites.claim(expected: QrScanFixture.scannedQr) == nil)
    #expect(fixture.sentAuths.isEmpty)
    #expect(fixture.validateConnectionCode.calls.isEmpty)
  }

  @Test("a link whose payload has no name is dropped and says invalid")
  func linkWithNoNameIsDropped() async {
    fixture.stubScanReady()
    let viewModel = await fixture.appearedViewModel()

    fixture.pendingInvites.offer("not json")
    #expect(await waitUntil { fixture.pendingInvites.waitingNow == nil })
    await fixture.settle(viewModel)

    #expect(fixture.linkConfirmation.link == nil)
    #expect(fixture.pendingInvites.claim(expected: "not json") == nil)
    #expect(fixture.invalidNotices.count == 1)
  }

  @Test("a link read from a QR code waits for its confirmation like one opened from outside")
  func linkInAQrCodeWaitsForItsConfirmation() async {
    fixture.stubScanReady()
    let viewModel = await fixture.appearedViewModel()

    viewModel.onQrCodeScanned(InviteLinkCodec.encode(QrScanFixture.scannedQr), intake: .camera)

    #expect(await waitUntil { fixture.linkConfirmation.link == LinkConfirm(name: "Bojana") })
    #expect(fixture.validateConnectionCode.calls.isEmpty)
    #expect(fixture.sentAuths.isEmpty)
  }

  @Test("a link in a QR code that was cancelled is not offered again while the camera reads it")
  func cancelledQrLinkStaysCancelled() async {
    fixture.stubScanReady()
    let viewModel = await fixture.appearedViewModel()
    let link = InviteLinkCodec.encode(QrScanFixture.scannedQr)
    viewModel.onQrCodeScanned(link, intake: .camera)
    #expect(await waitUntil { fixture.linkConfirmation.link == LinkConfirm(name: "Bojana") })

    fixture.linkConfirmation.dismiss()
    #expect(fixture.linkConfirmation.link == nil)

    // The camera reads the same code frame after frame, for longer than the cooldown
    for _ in 0..<4 {
      fixture.wallClock.advance(by: .milliseconds(viewModel.state.scanCooldownMs - 1))
      viewModel.onQrCodeScanned(link, intake: .camera)
    }
    await fixture.settle(viewModel)

    #expect(fixture.linkConfirmation.link == nil)
    #expect(fixture.pendingInvites.waitingNow == nil)
    #expect(fixture.validateConnectionCode.calls.isEmpty)
  }

  @Test("a cancelled QR link is offered again once the camera has lost it for the cooldown")
  func cancelledQrLinkComesBackAfterTheCooldown() async {
    fixture.stubScanReady()
    let viewModel = await fixture.appearedViewModel()
    let link = InviteLinkCodec.encode(QrScanFixture.scannedQr)
    viewModel.onQrCodeScanned(link, intake: .camera)
    #expect(await waitUntil { fixture.linkConfirmation.link == LinkConfirm(name: "Bojana") })
    fixture.linkConfirmation.dismiss()

    fixture.wallClock.advance(by: .milliseconds(viewModel.state.scanCooldownMs))
    viewModel.onQrCodeScanned(link, intake: .camera)

    #expect(await waitUntil { fixture.linkConfirmation.link == LinkConfirm(name: "Bojana") })
  }

  @Test("a QR link that was added is not offered over the running flow, and another link is")
  func addedQrLinkIsNotOfferedAgain() async {
    fixture.stubScanReady()
    fixture.socket.connected = false
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    let viewModel = await fixture.appearedViewModel()
    let link = InviteLinkCodec.encode(QrScanFixture.scannedQr)
    viewModel.onQrCodeScanned(link, intake: .camera)
    #expect(await waitUntil { fixture.linkConfirmation.link == LinkConfirm(name: "Bojana") })
    fixture.wallClock.advance(by: .milliseconds(InviteLinkConfirmation.addDebounceMs))

    viewModel.onLinkConfirmed("Bojana")
    await fixture.settle(viewModel)
    #expect(fixture.validateConnectionCode.calls == [QrScanFixture.scannedQr])

    // The same link stays in view for longer than the scan's own cooldown, while the AUTH is slow
    for _ in 0..<4 {
      fixture.wallClock.advance(by: .milliseconds(viewModel.state.scanCooldownMs - 1))
      viewModel.onQrCodeScanned(link, intake: .camera)
    }
    await fixture.settle(viewModel)
    #expect(fixture.linkConfirmation.link == nil)
    #expect(fixture.pendingInvites.waitingNow == nil)

    // A different link is not held back
    let other = QrScanFixture.scannedQr.replacingOccurrences(of: "Bojana", with: "Mallory")
    viewModel.onQrCodeScanned(InviteLinkCodec.encode(other), intake: .camera)
    #expect(await waitUntil { fixture.linkConfirmation.link == LinkConfirm(name: "Mallory") })
  }

  @Test("the link confirmation and its name are never in a description")
  func linkConfirmDescriptionNamesNothing() {
    let confirm = LinkConfirm(name: "Bojana")

    #expect(String(describing: confirm) == "LinkConfirm")
    #expect(String(reflecting: confirm) == "LinkConfirm")
  }
}
