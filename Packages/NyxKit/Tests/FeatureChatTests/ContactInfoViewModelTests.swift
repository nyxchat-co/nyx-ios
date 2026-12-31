import Foundation
import NyxDomain
import NyxTestSupport
import Testing
import os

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

  private func opened(
    verified: Bool = false, shows: ContactSecurity? = nil,
    makeAvatar: @escaping AvatarMaking = { _ in nil }
  ) async -> ContactInfoViewModel {
    verification.stub { [security = shows ?? security(verified: verified)] in
      $0.securityOf = { _ in security }
    }
    let viewModel = ContactInfoViewModel(
      conversationId: "chat",
      getContactSecurity: GetContactSecurityUseCase(verification: verification),
      confirmDigitsMatch: ConfirmDigitsMatchUseCase(verification: verification),
      clearVerification: ClearContactVerificationUseCase(verification: verification),
      setNickname: SetContactNicknameUseCase(contactRepository: contacts),
      setPicture: SetContactPictureUseCase(contactRepository: contacts),
      makeAvatar: makeAvatar)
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

  @Test("the name field stores what differs from what shows, and their own name as no nickname")
  func nameIsStored() async {
    let viewModel = await opened()
    #expect(viewModel.state.nicknameDraft == "Bojana")

    viewModel.onNicknameSaved()
    viewModel.onNicknameDraftChanged("  Brale ")
    // Done, then the field losing focus, then the sheet closing
    viewModel.onNicknameSaved()
    viewModel.onNicknameSaved()
    viewModel.onNicknameSaved()
    #expect(viewModel.state.security?.contactName == "Brale")
    viewModel.onNicknameDraftChanged("Bojana")
    viewModel.onNicknameSaved()
    viewModel.onNicknameDraftChanged(" ")
    viewModel.onNicknameSaved()
    #expect(viewModel.state.nicknameDraft == "Bojana")

    await waitUntil { contacts.calls.count == 2 && viewModel.runningJobCount == 0 }
    #expect(
      contacts.calls == [
        .setNickname(conversationId: "chat", nickname: "Brale"),
        .setNickname(conversationId: "chat", nickname: nil),
      ])

    viewModel.onNicknameDraftChanged(String(repeating: "x", count: 60))
    #expect(viewModel.state.nicknameDraft.count == 50)
  }

  @Test("a name that could not be stored is shown as it is stored again")
  func failedNameWrite() async {
    let viewModel = await opened()
    contacts.stub { $0.setNickname = { _, _ in throw TestFailure() } }

    viewModel.onNicknameDraftChanged("Brale")
    viewModel.onNicknameSaved()

    await waitUntil { viewModel.state.security?.nickname == nil }
    #expect(viewModel.state.security?.contactName == "Bojana")
  }

  @Test("a picked photo is stored as their picture at once, and a second pick waits for it")
  func pictureIsStored() async {
    let (gate, release) = AsyncStream.makeStream(of: Void.self)
    let made = OSAllocatedUnfairLock(initialState: [Data]())
    let viewModel = await opened(makeAvatar: { photo in
      made.withLock { $0.append(photo) }
      for await _ in gate { break }
      return photo + Data([9])
    })
    viewModel.onNicknameDraftChanged("Bra")

    viewModel.onPicturePicked(Data([1]))
    viewModel.onPicturePicked(Data([2]))
    viewModel.onPictureRemoved()
    #expect(viewModel.state.isMakingPicture)
    release.yield()

    await waitUntil { !viewModel.state.isMakingPicture }
    #expect(made.withLock { $0 } == [Data([1])])
    #expect(contacts.calls == [.setPicture(conversationId: "chat", jpeg: Data([1, 9]))])
    // The name being typed is left as it is
    #expect(viewModel.state.nicknameDraft == "Bra")

    viewModel.onPictureRemoved()
    await waitUntil { contacts.calls.count == 2 && !viewModel.state.isMakingPicture }
    #expect(contacts.calls.last == .setPicture(conversationId: "chat", jpeg: nil))
    #expect(!viewModel.state.pictureFailed)
  }

  @Test("a photo that makes no picture writes nothing and is told")
  func refusedPhoto() async {
    let viewModel = await opened()

    viewModel.onPicturePicked(Data([1]))

    await waitUntil { viewModel.state.pictureFailed && !viewModel.state.isMakingPicture }
    #expect(contacts.calls.isEmpty)
  }

  @Test(
    "their own name cut to the length of a nickname is no nickname",
    arguments: [
      String(repeating: "x", count: 64), String(repeating: "\u{1F600}", count: 30),
      String(repeating: "x", count: 49) + " yz",
    ])
  func longNameIsNoNickname(theirs: String) async {
    let viewModel = await opened(
      shows: ContactSecurity(
        contactName: theirs, theirName: theirs, verified: false, digits: digits, link: "l"))

    // The field gives back what it shows, held to its length
    viewModel.onNicknameDraftChanged(theirs)
    viewModel.onNicknameSaved()

    #expect(viewModel.state.security?.nickname == nil)
    #expect(viewModel.runningJobCount == 0)
    #expect(contacts.calls.isEmpty)
  }

  @Test("a name typed, and a photo loaded, after the chat was left are still stored")
  func storedAfterTheChatIsLeft() async {
    let viewModel = await opened(makeAvatar: { $0 })
    viewModel.onNicknameDraftChanged("Brale")

    // The chat left the stack, which ends the view model's jobs before the sheet goes
    viewModel.clear()
    viewModel.onNicknameSaved()
    viewModel.onPicturePicked(Data([1]))

    await waitUntil { contacts.calls.count == 2 }
    #expect(
      contacts.calls.contains(.setNickname(conversationId: "chat", nickname: "Brale")))
    #expect(contacts.calls.contains(.setPicture(conversationId: "chat", jpeg: Data([1]))))
  }

  @Test("a photo still loading holds the picture, and one that cannot be loaded is told")
  func photoIsLoaded() async {
    let viewModel = await opened(makeAvatar: { $0 })

    viewModel.onPictureLoading()
    viewModel.onPictureRemoved()
    #expect(viewModel.state.isMakingPicture)
    viewModel.onPictureLoadFailed()
    #expect(viewModel.state.pictureFailed && !viewModel.state.isMakingPicture)
    #expect(contacts.calls.isEmpty)

    viewModel.onPictureLoading()
    #expect(!viewModel.state.pictureFailed)
    viewModel.onPicturePicked(Data([1]))
    await waitUntil { !viewModel.state.isMakingPicture }
    #expect(contacts.calls == [.setPicture(conversationId: "chat", jpeg: Data([1]))])
  }
}

private struct TestFailure: Error {}
