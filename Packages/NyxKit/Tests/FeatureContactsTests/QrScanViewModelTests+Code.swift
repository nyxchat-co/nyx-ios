import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import FeatureContacts

/// Entering the one-time word code of a contact.
extension QrScanViewModelTests {
  private static let codeText = "furnace prefer entire title organ flower miracle someone"
  private static let kem = Data(repeating: 3, count: 1184)

  struct TakeCase: Sendable, CustomTestStringConvertible {
    let take: CodeTake
    let problem: CodeEntryProblem
    var testDescription: String { "\(problem)" }
  }

  struct TextCase: Sendable, CustomTestStringConvertible {
    let text: String
    let problem: CodeEntryProblem
    var testDescription: String { "\(problem)" }
  }

  /// Everything a code request needs up to the mediator's answer to the take.
  private func codeViewModel(
    taking take: CodeTake, canSendFrom: (@Sendable (String) async -> Bool)? = nil
  ) async -> QrScanViewModel {
    fixture.stubScanReady()
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    fixture.invites.stub {
      $0.sendAuthMessage = { _, _ in .success("auth-id") }
      $0.takeInviteCode = { _, _, _ in take }
      $0.sendInviteMessage = { _, _, _, _, _ in .success("invite-id") }
    }
    return await fixture.appearedViewModel(canSendFrom: canSendFrom)
  }

  private func takenVia() -> [String] {
    fixture.invites.calls.compactMap {
      if case .takeInviteCode(let via, _) = $0 { via } else { nil }
    }
  }

  private var claims: [Data] {
    fixture.invites.calls.compactMap {
      if case .takeInviteCode(_, let claim) = $0 { claim } else { nil }
    }
  }

  private var taken: CodeTake {
    .taken(
      did: "did:peer:2.EzCodeOwner", nonce: "owner-nonce", keys: QrScanFixture.scannedKeys,
      kem: Self.kem)
  }

  @Test(
    "a code is sent as an INVITE on a fresh DID, with the profile name, the note and the KEM key")
  func codeRequestIsSent() async {
    let viewModel = await codeViewModel(taking: taken)

    viewModel.onCodeSubmitted(Self.codeText, note: " hello ")
    await fixture.settle(viewModel)

    #expect(viewModel.state.codeEntry == CodeEntryState(sent: true))
    #expect(takenVia() == [QrScanFixture.myPairwiseDid])
    #expect(
      fixture.sentInvites == [
        .sendInviteMessage(
          myDid: QrScanFixture.myPairwiseDid, contactDid: "did:peer:2.EzCodeOwner",
          nonce: "owner-nonce", contactName: "Sara", keys: QrScanFixture.scannedKeys,
          kem: Self.kem, note: "hello")
      ])
    #expect(fixture.createdConversations.count == 1)
  }

  @Test(
    "a code the mediator refuses ends in its problem, with no INVITE and no row",
    arguments: [
      TakeCase(take: .invalid, problem: .invalid),
      TakeCase(
        take: .rateLimited(retryAfterSeconds: 30), problem: .rateLimited(retryAfterSeconds: 30)),
      TakeCase(take: .unavailable, problem: .failed),
    ])
  func takeProblems(_ item: TakeCase) async {
    let viewModel = await codeViewModel(taking: item.take)

    viewModel.onCodeSubmitted(Self.codeText, note: "")
    await fixture.settle(viewModel)

    #expect(viewModel.state.codeEntry == CodeEntryState(problem: item.problem))
    #expect(fixture.sentInvites.isEmpty)
    #expect(fixture.createdConversations.isEmpty)
  }

  @Test(
    "a code that does not read ends in its problem with nothing sent",
    arguments: [
      TextCase(
        text: "furnace prefer entire zzzzzz organ flower miracle someone",
        problem: .unknownWord(position: 4)),
      TextCase(
        text: "prefer furnace entire title organ flower miracle someone", problem: .checksum),
      TextCase(text: "furnace prefer entire title organ flower miracle", problem: .length),
    ])
  func textProblems(_ item: TextCase) async {
    let viewModel = await codeViewModel(taking: taken)

    viewModel.onCodeSubmitted(item.text, note: "")
    await fixture.settle(viewModel)

    #expect(viewModel.state.codeEntry == CodeEntryState(problem: item.problem))
    #expect(fixture.generatedDids.isEmpty)
    #expect(fixture.invites.calls.isEmpty)
  }

  @Test(
    "with the mediator down a code is not sent, and the sheet says which it is",
    arguments: [
      (NetworkStatus.noConnection, CodeEntryProblem.noInternet),
      (NetworkStatus.connected, CodeEntryProblem.noConnection),
    ])
  func codeWithoutConnection(status: NetworkStatus, problem: CodeEntryProblem) async {
    let viewModel = await codeViewModel(taking: taken)
    fixture.socket.connected = false
    fixture.connectionWait.network.setStatus(status)

    viewModel.onCodeSubmitted(Self.codeText, note: "")
    await fixture.giveUpWaiting()
    await fixture.settle(viewModel)

    #expect(viewModel.state.codeEntry == CodeEntryState(problem: problem))
    #expect(fixture.sentAuths.isEmpty)
    #expect(fixture.sentInvites.isEmpty)
  }

  @Test(
    "a typed code waits for the socket, and closing the sheet or the screen ends the wait",
    arguments: [true, false])
  func closingEndsTheWait(sheet: Bool) async {
    let viewModel = await codeViewModel(taking: taken)
    fixture.socket.connected = false
    viewModel.onCodeSubmitted(Self.codeText, note: "")
    #expect(await fixture.connectionWait.isWaiting())
    #expect(viewModel.state.codeEntry.isConnecting)

    if sheet {
      viewModel.onCodeEntryDismissed()
    } else {
      viewModel.onScanScreenClosed()
    }
    await fixture.settle(viewModel)
    fixture.socket.connected = true

    #expect(viewModel.state.codeEntry == CodeEntryState())
    #expect(fixture.sentAuths.isEmpty)
    #expect(fixture.sentInvites.isEmpty)
  }

  @Test("a retry after the mediator was unavailable takes with the same claim from the same DID")
  func retryReusesTheClaim() async {
    let viewModel = await codeViewModel(taking: .unavailable)
    viewModel.onCodeSubmitted(Self.codeText, note: "")
    await fixture.settle(viewModel)
    #expect(viewModel.state.codeEntry == CodeEntryState(problem: .failed))
    let owner = taken
    fixture.invites.stub { $0.takeInviteCode = { _, _, _ in owner } }

    viewModel.onCodeSubmitted(Self.codeText, note: "")
    await fixture.settle(viewModel)

    #expect(viewModel.state.codeEntry == CodeEntryState(sent: true))
    #expect(claims.count == 2 && claims[0] == claims[1])
    #expect(fixture.generatedDids.count == 1)
    #expect(
      fixture.invites.calls.filter { $0 == .withdrawInviteDid(QrScanFixture.myPairwiseDid) }.isEmpty
    )
  }

  @Test("giving up a code that was never sent withdraws its receive DID")
  func dismissWithdrawsTheDid() async {
    let viewModel = await codeViewModel(taking: .unavailable)
    viewModel.onCodeSubmitted(Self.codeText, note: "")
    await fixture.settle(viewModel)

    viewModel.onCodeEntryDismissed()

    #expect(
      await waitUntil {
        fixture.invites.calls.contains(.withdrawInviteDid(QrScanFixture.myPairwiseDid))
      })
  }

  @Test("locking the app wipes the kept attempt, so the next try starts from a new DID and claim")
  func lockWipesTheAttempt() async {
    let viewModel = await codeViewModel(taking: .unavailable)
    viewModel.onCodeSubmitted(Self.codeText, note: "")
    await fixture.settle(viewModel)

    viewModel.onAppLocked()
    #expect(
      await waitUntil {
        fixture.invites.calls.contains(.withdrawInviteDid(QrScanFixture.myPairwiseDid))
      })
    viewModel.onCodeSubmitted(Self.codeText, note: "")
    await fixture.settle(viewModel)

    #expect(fixture.generatedDids.count == 2)
    #expect(claims.count == 2 && claims[0] != claims[1])
  }

  @Test("an INVITE refused for payment is sent later with the invite already taken, after a lock")
  func unpaidCodeIsResumed() async {
    let viewModel = await codeViewModel(taking: taken)
    fixture.invites.stub {
      $0.sendInviteMessage = { _, _, _, _, _ in .failure(PaymentRequiredError()) }
    }
    viewModel.onCodeSubmitted(Self.codeText, note: "")
    await fixture.settle(viewModel)
    #expect(viewModel.state.codeEntry == CodeEntryState(problem: .failed))
    viewModel.onCodeEntryDismissed()
    viewModel.onAppLocked()

    // The next session makes its own view model, and the mediator no longer serves the slot
    fixture.invites.stub {
      $0.takeInviteCode = { _, _, _ in .invalid }
      $0.sendInviteMessage = { _, _, _, _, _ in .success("invite-id") }
    }
    let next = fixture.makeViewModel(canSendFrom: { _ in true })
    next.onCodeSubmitted(Self.codeText, note: "")

    #expect(await waitUntil { next.state.codeEntry == CodeEntryState(sent: true) })
    #expect(claims.count == 1 && fixture.generatedDids.count == 1)
    #expect(fixture.sentAuths.count == 2 && fixture.sentInvites.count == 2)
    #expect(!fixture.invites.calls.contains(.withdrawInviteDid(QrScanFixture.myPairwiseDid)))
  }

  @Test("a code is let through on a link of its own while the main socket is down")
  func codeOnAMailboxLink() async {
    let viewModel = await codeViewModel(taking: taken, canSendFrom: { _ in true })
    fixture.socket.connected = false
    #expect(await waitUntil { !viewModel.state.isWebSocketConnected })

    viewModel.onCodeSubmitted(Self.codeText, note: "")
    await fixture.settle(viewModel)

    #expect(viewModel.state.codeEntry == CodeEntryState(sent: true))
  }

  @Test("the nickname and the note are cut by scalar, the nickname to 50 UTF-16 units")
  func fieldsAreCutByScalar() {
    let flags = String(repeating: "\u{1F600}", count: 60)

    #expect(QrScanViewModel.cut(flags, scalars: 50, utf16: 50).unicodeScalars.count == 25)
    #expect(
      QrScanViewModel.cut(String(repeating: "e\u{301}", count: 400), scalars: 140).unicodeScalars
        .count == 140)
  }

  // MARK: A linked device

  private func linkedViewModel(_ relay: ScriptedCodeRelay) async -> QrScanViewModel {
    fixture.stubScanReady()
    return await fixture.appearedViewModel(codeRelay: relay)
  }

  @Test("a linked device hands the words to the main device and makes no DID or INVITE of its own")
  func linkedDeviceAsksTheMainDevice() async {
    let relay = ScriptedCodeRelay(isLinked: true, answer: .taken)
    let viewModel = await linkedViewModel(relay)

    viewModel.onCodeSubmitted(Self.codeText, note: "ignored")
    await fixture.settle(viewModel)

    #expect(viewModel.state.codeEntry == CodeEntryState(sent: true))
    #expect(relay.words == [Self.codeText])
    #expect(fixture.generatedDids.isEmpty)
    #expect(fixture.invites.calls.isEmpty)
    #expect(fixture.createdConversations.isEmpty)
  }

  @Test(
    "a linked device says when its main device did not answer or would not take the code",
    arguments: [
      (CodeRelayAnswer.mainAway, CodeEntryProblem.mainDeviceAway),
      (CodeRelayAnswer.refused, CodeEntryProblem.failed),
      (CodeRelayAnswer.invalid, CodeEntryProblem.invalid),
      (CodeRelayAnswer.mainOnly, CodeEntryProblem.mainOnly),
    ])
  func linkedDeviceProblems(answer: CodeRelayAnswer, problem: CodeEntryProblem) async {
    let viewModel = await linkedViewModel(ScriptedCodeRelay(isLinked: true, answer: answer))

    viewModel.onCodeSubmitted(Self.codeText, note: "")
    await fixture.settle(viewModel)

    #expect(viewModel.state.codeEntry == CodeEntryState(problem: problem))
  }

  @Test("a linked device hands a scanned QR code to the main device and makes no DID of its own")
  func linkedDeviceScansThroughTheMainDevice() async {
    let relay = ScriptedCodeRelay(isLinked: true, answer: .taken)
    let viewModel = await linkedViewModel(relay)

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(relay.scanned == [QrScanFixture.scannedQr])
    #expect(viewModel.state.connectionFlowComplete)
    #expect(fixture.generatedDids.isEmpty)
    #expect(fixture.invites.calls.isEmpty)
  }

  @Test(
    "a linked device names why the main device did not take a scanned code",
    arguments: [
      (CodeRelayAnswer.mainAway, QrScanError.mainDeviceAway),
      (CodeRelayAnswer.known, QrScanError.alreadyContact),
      (CodeRelayAnswer.invalid, QrScanError.invalidFormat),
      (CodeRelayAnswer.refused, QrScanError.invitationSendFailed),
      (CodeRelayAnswer.mainOnly, QrScanError.mainOnly),
    ])
  func linkedDeviceScanProblems(answer: CodeRelayAnswer, error: QrScanError) async {
    let viewModel = await linkedViewModel(ScriptedCodeRelay(isLinked: true, answer: answer))

    viewModel.onQrCodeScanned(QrScanFixture.scannedQr, intake: .camera)
    await fixture.settle(viewModel)

    #expect(viewModel.state.error == error)
    #expect(!viewModel.state.connectionFlowComplete)
  }

  @Test("the main device takes a code itself, whatever relay it holds")
  func mainDeviceTakesItself() async {
    fixture.stubScanReady()
    fixture.navia.stub { $0.generateDID = { _, _ in .success(QrScanFixture.myPairwiseDid) } }
    let owner = taken
    fixture.invites.stub {
      $0.sendAuthMessage = { _, _ in .success("auth-id") }
      $0.takeInviteCode = { _, _, _ in owner }
      $0.sendInviteMessage = { _, _, _, _, _ in .success("invite-id") }
    }
    let relay = ScriptedCodeRelay(isLinked: false, answer: .taken)
    let viewModel = await fixture.appearedViewModel(codeRelay: relay)

    viewModel.onCodeSubmitted(Self.codeText, note: "")
    await fixture.settle(viewModel)

    #expect(viewModel.state.codeEntry == CodeEntryState(sent: true))
    #expect(relay.words.isEmpty)
    #expect(fixture.sentInvites.count == 1)
  }
}

final class ScriptedCodeRelay: CodeRelay {
  private let linked: Bool
  private let answer: CodeRelayAnswer
  private let taken = OSAllocatedUnfairLock(initialState: [String]())

  init(isLinked: Bool, answer: CodeRelayAnswer) {
    linked = isLinked
    self.answer = answer
  }

  var words: [String] { taken.withLock { $0 } }
  var scanned: [String] { scans.withLock { $0 } }
  private let scans = OSAllocatedUnfairLock(initialState: [String]())

  func scan(text: String) async -> CodeRelayAnswer {
    scans.withLock { $0.append(text) }
    return answer
  }

  func isLinked() async -> Bool { linked }

  func take(words: String) async -> CodeRelayAnswer {
    taken.withLock { $0.append(words) }
    return answer
  }
}
