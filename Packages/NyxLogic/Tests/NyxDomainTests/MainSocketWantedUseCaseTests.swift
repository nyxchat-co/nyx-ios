import NyxLogicTestSupport
import Testing

@testable import NyxDomain

@Suite struct MainSocketWantedUseCaseTests {
  private let invites = FakeInviteRepository()
  private let routing = FakeMediatorRoutingRepository()
  private let registry = FakeMailboxRegistry()

  private struct Mode: MaximumAnonymityRepository {
    let isOn: Bool
    func observe() -> AsyncStream<Bool> { AsyncStream { $0.finish() } }
    func setOn(_ on: Bool) async throws {}
  }

  private func wanted(modeOn: Bool = true, withdrawalOwed: Bool = false) async -> Bool {
    await MainSocketWantedUseCase(
      inviteRepository: invites, mediatorRoutingRepository: routing, mailboxRegistry: registry,
      anonymity: Mode(isOn: modeOn), pushWithdrawalOwed: { withdrawalOwed })()
  }

  @Test("an account whose every receive DID is a mailbox does not want the main socket")
  func onlyMailboxes() async {
    registry.dids = ["did:mailbox"]
    routing.conversationDids = ["did:mailbox"]
    #expect(await !wanted())
  }

  @Test("a chat that is moving keeps the main socket wanted until its old DID is closed")
  func rotationKeepsIt() async {
    registry.dids = ["did:mailbox"]
    routing.conversationDids = ["did:mailbox"]
    registry.rotating = ["did:old"]
    #expect(await wanted())

    registry.rotating = []
    #expect(await !wanted())
  }

  @Test("with the mode off the main socket is wanted, whatever mailboxes are left")
  func modeOffWantsIt() async {
    registry.dids = ["did:mailbox"]
    routing.conversationDids = ["did:mailbox"]

    #expect(await wanted(modeOn: false))
  }

  @Test("an owed push withdrawal keeps the main socket wanted, mailboxes only")
  func owedWithdrawalWantsIt() async {
    registry.dids = ["did:mailbox"]
    routing.conversationDids = ["did:mailbox"]

    #expect(await wanted(withdrawalOwed: true))
    #expect(await !wanted(withdrawalOwed: false))
  }
}
