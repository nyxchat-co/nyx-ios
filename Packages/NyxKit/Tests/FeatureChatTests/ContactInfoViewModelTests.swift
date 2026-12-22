import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureChat

/// The contact sheet's state: nyx-android's `ContactInfoViewModelTest`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ContactInfoViewModelTests {
  private let verification = FakeContactVerificationRepository()
  private let contacts = FakeContactRepository()
  private let digits = String(repeating: "1234567890", count: 6)

  private func security(verified: Bool) -> ContactSecurity {
    ContactSecurity(
      contactName: "Bojana", verified: verified, digits: digits,
      link: "https://invite.nyxchat.co/v#x")
  }

  private func opened(verified: Bool = false) async -> ContactInfoViewModel {
    verification.stub { [security = security(verified: verified)] in
      $0.securityOf = { _ in security }
    }
    let viewModel = ContactInfoViewModel(
      conversationId: "chat",
      getContactSecurity: GetContactSecurityUseCase(verification: verification),
      confirmDigitsMatch: ConfirmDigitsMatchUseCase(verification: verification),
      clearVerification: ClearContactVerificationUseCase(verification: verification),
      setNickname: SetContactNicknameUseCase(contactRepository: contacts))
    viewModel.onOpened()
    await waitUntil { viewModel.state.security != nil }
    return viewModel
  }

  @Test("opens with the security of the chat read and Advanced closed")
  func readsTheSecurityOnOpen() async {
    let viewModel = await opened()

    #expect(viewModel.state.security == security(verified: false))
    #expect(!viewModel.state.advancedOpen)
    #expect(viewModel.state.security?.digitGroups.count == 12)
  }

  @Test("Advanced opens and closes, and starts closed on every opening")
  func advancedToggles() async {
    let viewModel = await opened()

    viewModel.onAdvancedToggled()
    #expect(viewModel.state.advancedOpen)
    viewModel.onAdvancedToggled()
    #expect(!viewModel.state.advancedOpen)

    viewModel.onAdvancedToggled()
    viewModel.onOpened()
    #expect(!viewModel.state.advancedOpen)
  }

  @Test("a chat verified elsewhere shows as verified when the sheet opens again")
  func readsAgainOnReopen() async {
    let viewModel = await opened()
    verification.stub { [verified = security(verified: true)] in $0.securityOf = { _ in verified } }

    viewModel.onOpened()

    await waitUntil { viewModel.state.security?.verified == true }
    #expect(viewModel.state.security?.verified == true)
  }

  @Test("matching digits mark the chat verified by DIGITS and read it again")
  func digitsMatchVerifies() async {
    let viewModel = await opened()
    verification.stub { [verified = security(verified: true)] in $0.securityOf = { _ in verified } }

    viewModel.onDigitsMatch()

    await waitUntil { viewModel.state.security?.verified == true && !viewModel.state.isWriting }
    #expect(verification.calls.contains(.markVerified(conversationId: "chat", via: .digits)))
    #expect(viewModel.state.security?.verified == true)
  }

  @Test("a chat that is verified already, or has no security, is not marked")
  func nothingToMark() async {
    let verified = await opened(verified: true)
    verified.onDigitsMatch()

    verification.stub { $0.securityOf = { _ in nil } }
    verified.onOpened()
    await waitUntil { verified.state.security == nil }
    verified.onDigitsMatch()

    #expect(
      !verification.calls.contains { call in
        if case .markVerified = call { true } else { false }
      })
  }

  @Test("a failed write leaves the chat as it was and the button free")
  func failedWriteKeepsTheChat() async {
    let viewModel = await opened()
    verification.stub { $0.markVerified = { _, _ in throw TestFailure() } }

    viewModel.onDigitsMatch()

    await waitUntil {
      verification.calls.contains(.markVerified(conversationId: "chat", via: .digits))
    }
    await waitUntil { !viewModel.state.isWriting }
    #expect(viewModel.state.security?.verified == false)
    #expect(!viewModel.state.isWriting)
  }

  @Test("a tap on Clear verification clears at once, reads again and leaves Advanced open")
  func clearVerificationClears() async {
    let viewModel = await opened(verified: true)
    viewModel.onAdvancedToggled()
    verification.stub { [unverified = security(verified: false)] in
      $0.securityOf = { _ in unverified }
    }

    viewModel.onClearVerificationClicked()

    await waitUntil { viewModel.state.security?.verified == false && !viewModel.state.isWriting }
    #expect(verification.calls.contains(.clearVerification(conversationId: "chat")))
    #expect(viewModel.state.advancedOpen)
  }

  @Test("a failed clear leaves the chat verified and the button free")
  func failedClearKeepsTheChat() async {
    let viewModel = await opened(verified: true)
    verification.stub { $0.clearVerification = { _ in throw TestFailure() } }

    viewModel.onClearVerificationClicked()

    await waitUntil { verification.calls.contains(.clearVerification(conversationId: "chat")) }
    await waitUntil { !viewModel.state.isWriting }
    #expect(viewModel.state.security?.verified == true)
  }

  @Test("an unverified chat cannot be cleared")
  func unverifiedChatIsNotCleared() async {
    let viewModel = await opened()

    viewModel.onClearVerificationClicked()

    #expect(!verification.calls.contains(.clearVerification(conversationId: "chat")))
  }

  @Test("only an active direct chat has a contact sheet")
  func contactInfoForActiveDirectChatsOnly() {
    func chat(_ type: ConversationType, _ status: ConversationStatus) -> Conversation {
      Conversation(
        id: "c", name: "n", participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
        createdAt: 0, updatedAt: 0, type: type, status: status, avatarUrl: nil)
    }

    #expect(chat(.direct, .active).hasContactInfo)
    #expect(!chat(.direct, .pending).hasContactInfo)
    for type in [ConversationType.group, .whistle, .noteToSelf] {
      #expect(!chat(type, .active).hasContactInfo, "\(type)")
    }
  }

  @Test("saving a typed nickname writes it, and a blank draft takes it off")
  func nicknameIsSavedOrCleared() async {
    let viewModel = await opened()

    viewModel.onNicknameEditClicked()
    viewModel.onNicknameDraftChanged("Brale")
    viewModel.onNicknameSaved()
    await waitUntil { !viewModel.state.isWriting && !viewModel.state.isEditingNickname }

    viewModel.onNicknameEditClicked()
    viewModel.onNicknameDraftChanged("")
    viewModel.onNicknameSaved()
    await waitUntil { contacts.calls.count == 2 && !viewModel.state.isWriting }

    #expect(
      contacts.calls == [
        .setNickname(conversationId: "chat", nickname: "Brale"),
        .setNickname(conversationId: "chat", nickname: ""),
      ])
  }

  @Test("the field opens on the nickname there is, is held to 50 characters and cancels")
  func nicknameEditing() async {
    verification.stub {
      [
        nicknamed = ContactSecurity(
          contactName: "Brale", nickname: "Brale", theirName: "Bojana", verified: false,
          digits: digits,
          link: "l")
      ] in $0.securityOf = { _ in nicknamed }
    }
    let viewModel = ContactInfoViewModel(
      conversationId: "chat",
      getContactSecurity: GetContactSecurityUseCase(verification: verification),
      confirmDigitsMatch: ConfirmDigitsMatchUseCase(verification: verification),
      clearVerification: ClearContactVerificationUseCase(verification: verification),
      setNickname: SetContactNicknameUseCase(contactRepository: contacts))
    viewModel.onOpened()
    await waitUntil { viewModel.state.security != nil }

    viewModel.onNicknameEditClicked()
    #expect(viewModel.state.nicknameDraft == "Brale")
    viewModel.onNicknameDraftChanged(String(repeating: "x", count: 60))
    #expect(viewModel.state.nicknameDraft.count == 50)
    viewModel.onNicknameCancelled()

    #expect(!viewModel.state.isEditingNickname)
    #expect(contacts.calls.isEmpty)
  }
}

private struct TestFailure: Error {}
