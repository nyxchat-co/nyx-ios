import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// The chat's disappearing-messages timer and the view-once switch, as Android's chat view model
/// tests check them, with the cases iOS adds. The timer is offered in a live direct chat or group only, a choice
/// goes to `SetChatTimerUseCase`, and "View once" is offered for exactly one photo or video, sent
/// as such, with no text, in a chat with people.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelLifetimeTests {
  private let fixture = ChatFixture()

  // MARK: Timer

  @Test("should offer the timer in a live direct chat and a live group")
  func timerOffered() async {
    let direct = await fixture.loadedViewModel()
    #expect(direct.state.canSetTimer)

    let group = await ChatFixture().groupViewModel()
    #expect(group.state.canSetTimer)
  }

  @Test("should not offer the timer in a whistle thread, nor in a closed chat")
  func timerNotOffered() async {
    let whistle = await fixture.whistleViewModel()
    #expect(!whistle.state.canSetTimer)

    var closed = ChatFixture.testConversation()
    closed.status = .closed
    let other = ChatFixture()
    other.stubConversation(closed)
    other.stubMessages([])
    let vm = await other.loadedViewModel()
    #expect(!vm.state.canSetTimer)
  }

  @Test("should open the timer sheet when the chat takes a timer, and close it on dismiss")
  func sheetOpens() async {
    let vm = await fixture.loadedViewModel()

    vm.onTimerSheetRequested()
    #expect(vm.state.showTimerSheet)

    vm.onTimerSheetDismissed()
    #expect(!vm.state.showTimerSheet)
  }

  @Test("should not open the timer sheet in a whistle thread")
  func sheetStaysShut() async {
    let vm = await fixture.whistleViewModel()

    vm.onTimerSheetRequested()

    #expect(!vm.state.showTimerSheet)
  }

  @Test("should store the chosen lifetime through the use case and close the sheet")
  func choiceIsStored() async {
    let vm = await fixture.loadedViewModel()
    vm.onTimerSheetRequested()

    vm.onTimerOptionChosen(3_600)
    #expect(await advanceUntilIdle(vm))

    #expect(!vm.state.showTimerSheet)
    #expect(
      fixture.setChatTimer.calls == [
        SetChatTimerParams(conversationId: ChatFixture.conversationId, secs: 3_600)
      ])
  }

  @Test("should pass 0 for off")
  func offIsZero() async {
    let vm = await fixture.loadedViewModel()

    vm.onTimerOptionChosen(0)
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.setChatTimer.calls.map(\.secs) == [0])
  }

  // MARK: View once

  @Test("should offer view once for one photo with no text, and for one video")
  func viewOnceOffered() async throws {
    let vm = await fixture.directViewModel()

    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true)
    #expect(vm.state.viewOnceOffered)

    vm.onRemoveAttachment(try #require(vm.state.pendingAttachments.first))
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo2, kind: .video), fromPhotoPicker: true)
    #expect(vm.state.viewOnceOffered)
  }

  @Test("should not offer view once for a file, two items, a caption or a whistle thread")
  func viewOnceNotOffered() async throws {
    let vm = await fixture.directViewModel()
    #expect(!vm.state.viewOnceOffered, "nothing held")

    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.document, kind: .file), fromPhotoPicker: false)
    #expect(!vm.state.viewOnceOffered, "a file")

    vm.onRemoveAttachment(try #require(vm.state.pendingAttachments.first))
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true)
    vm.updateMessageInput("look")
    #expect(!vm.state.viewOnceOffered, "a caption")
  }

  @Test("should not offer view once in a whistle thread")
  func viewOnceNotInAWhistle() async {
    let vm = await fixture.whistleViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true)

    #expect(!vm.state.viewOnceOffered)
  }

  @Test("should ignore the switch while view once is not offered")
  func switchIgnoredWhenNotOffered() async {
    let vm = await fixture.directViewModel()

    vm.onViewOnceChanged(true)

    #expect(!vm.state.viewOnce)
  }

  @Test("should send the held photo as view once when the switch is on, and put the switch back")
  func sendsViewOnce() async throws {
    let vm = await fixture.directViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true)
    vm.onViewOnceChanged(true)
    #expect(vm.state.viewOnce)

    vm.sendMessage()
    #expect(await settle(vm))

    let params = try #require(fixture.sendAttachments.calls.first)
    #expect(params.viewOnce)
    #expect(!vm.state.viewOnce)
  }

  @Test("should hold the send while a caption or a second item stands in the way of view once")
  func viewOnceIsNeverLost() async throws {
    let vm = await fixture.directViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true)
    vm.onViewOnceChanged(true)
    #expect(!vm.state.offersSendAsFile)

    // A share can still bring a text, and a slow pick a second photo
    vm.updateMessageInput("a caption")
    vm.sendMessage()
    #expect(await settle(vm))
    #expect(!vm.state.canSendDraft)
    #expect(vm.state.showsViewOnce)

    vm.updateMessageInput("")
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo2, kind: .image), fromPhotoPicker: true)
    vm.sendMessage()
    #expect(await settle(vm))
    #expect(!vm.state.canSendDraft)
    #expect(fixture.sendAttachments.calls.isEmpty)

    vm.onRemoveAttachment(try #require(vm.state.pendingAttachments.last))
    #expect(vm.state.viewOnce)
    vm.sendMessage()
    #expect(await settle(vm))
    #expect(fixture.sendAttachments.calls.map(\.viewOnce) == [true])
  }

  @Test("should send a photo as an ordinary message when the switch is off")
  func sendsOrdinary() async throws {
    let vm = await fixture.directViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true)

    vm.sendMessage()
    #expect(await settle(vm))

    #expect(try #require(fixture.sendAttachments.calls.first).viewOnce == false)
  }

  @Test("should turn the switch off when the held item is removed")
  func removeTurnsItOff() async throws {
    let vm = await fixture.directViewModel()
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true)
    vm.onViewOnceChanged(true)

    vm.onRemoveAttachment(try #require(vm.state.pendingAttachments.first))

    #expect(!vm.state.viewOnce)
  }

  @Test("should bring the switch back with the selection when the send is refused")
  func refusalBringsItBack() async {
    let vm = await fixture.directViewModel()
    fixture.sendAttachments.stub(
      throwing: AppError.validationError(
        message: "refused", field: SendAttachmentsUseCase.fieldItems))
    await fixture.hold(
      vm, OutgoingAttachment(sourceUri: TestSources.photo, kind: .image), fromPhotoPicker: true)
    vm.onViewOnceChanged(true)

    vm.sendMessage()
    #expect(await settle(vm))

    #expect(vm.state.pendingAttachments.count == 1)
    #expect(vm.state.viewOnce)
  }

  // MARK: Reading

  @Test("should mark nothing read while the chat is stopped, and what is unread once it starts")
  func readOnlyWhileVisible() async {
    fixture.stubConversation(ChatFixture.didConversation())
    fixture.stubMessages([
      ChatFixture.didMessage(id: "theirs", senderId: ChatFixture.otherDid, status: .delivered)
    ])
    let vm = fixture.makeViewModel()
    vm.onScreenStopped()
    vm.onAppear()
    #expect(await advanceUntilIdle(vm))
    #expect(fixture.markMessagesAsRead.calls.isEmpty)

    vm.onScreenStarted()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.markMessagesAsRead.calls.map(\.messageIds) == [["theirs"]])
  }

  @Test("should mark nothing read when the app comes back while a pushed screen covers the chat")
  func coveredChatStaysStopped() async {
    fixture.stubConversation(ChatFixture.didConversation())
    fixture.stubMessages([
      ChatFixture.didMessage(id: "theirs", senderId: ChatFixture.otherDid, status: .delivered)
    ])
    let vm = fixture.makeViewModel()
    // A screen was pushed over the chat, and the app went to the background and came back
    vm.onScreenShown(false)
    vm.onAppBecameActive()
    vm.onAppear()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.markMessagesAsRead.calls.isEmpty)

    // The pushed screen is popped: the chat is in view again and reads what arrived
    vm.onScreenShown(true)
    #expect(await advanceUntilIdle(vm))
    #expect(fixture.markMessagesAsRead.calls.map(\.messageIds) == [["theirs"]])
  }

  @Test("should mark what is unread when the app comes back to the chat that is in view")
  func shownChatStartsWhenTheAppReturns() async {
    fixture.stubConversation(ChatFixture.didConversation())
    fixture.stubMessages([
      ChatFixture.didMessage(id: "theirs", senderId: ChatFixture.otherDid, status: .delivered)
    ])
    let vm = fixture.makeViewModel()
    vm.onScreenStopped()
    vm.onAppear()
    #expect(await advanceUntilIdle(vm))
    #expect(fixture.markMessagesAsRead.calls.isEmpty)

    vm.onAppBecameActive()
    #expect(await advanceUntilIdle(vm))

    #expect(fixture.markMessagesAsRead.calls.map(\.messageIds) == [["theirs"]])
  }
}
