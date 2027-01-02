import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxLogicTestSupport
import Testing

@testable import FeatureChat

/// The message selection of a chat: nyx-android's `MessageSelectionViewModelTest`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MessageSelectionViewModelTests {
  private let repository = FakeMessageDeletionRepository()
  private let viewModel: MessageSelectionViewModel

  init() {
    viewModel = MessageSelectionViewModel(
      conversationId: "chat",
      deleteMessages: DeleteMessagesUseCase(
        repository: repository,
        flush: FlushControlOutboxUseCase(repository: FakeControlOutboxRepository())))
  }

  private func select(_ ids: [String]) {
    for id in ids { viewModel.toggle(id) }
  }

  @Test("starts with a message, toggles on a tap, and ends when the last one goes")
  func toggles() {
    viewModel.toggle("a")
    viewModel.toggle("b")
    #expect(viewModel.state.selectedIds == ["a", "b"])
    #expect(viewModel.state.isSelecting)

    viewModel.toggle("a")
    viewModel.toggle("b")

    #expect(viewModel.state == MessageSelectionState())
  }

  @Test(
    "a press on a tile selects its message once and keeps the attachment, whichever press is first",
    arguments: [[nil, "photo"], ["photo", nil]] as [[String?]])
  func pressOnATile(_ presses: [String?]) {
    for attachmentId in presses { viewModel.start("a", attachmentId: attachmentId) }

    #expect(viewModel.state.selectedIds == ["a"])
    #expect(viewModel.state.pressedAttachmentId == "photo")
  }

  @Test("forgets the pressed attachment once the selection is not that one message")
  func forgetsThePressed() {
    viewModel.start("a", attachmentId: "photo")
    viewModel.toggle("b")
    viewModel.toggle("b")
    #expect(viewModel.state.selectedIds == ["a"])
    #expect(viewModel.state.pressedAttachmentId == nil)

    viewModel.clear()
    viewModel.start("a", attachmentId: "photo")
    viewModel.toggle("a")
    #expect(viewModel.state == MessageSelectionState())

    // A press on another message's tile while one is selected changes nothing
    viewModel.start("a")
    viewModel.start("b", attachmentId: "other")
    #expect(viewModel.state.selectedIds == ["a"])
    #expect(viewModel.state.pressedAttachmentId == nil)
  }

  @Test("keeps the order of the taps, and leaves selection on clear with its sheets closed")
  func orderAndClear() {
    select(["x", "y", "z"])
    viewModel.openForward()
    viewModel.askDelete()
    #expect(viewModel.state.selectedIds == ["x", "y", "z"])
    #expect(viewModel.state.forwarding && viewModel.state.confirmingDelete)

    viewModel.clear()

    #expect(viewModel.state == MessageSelectionState())
  }

  @Test("opens the sheets only while something is selected")
  func sheetsNeedASelection() {
    viewModel.askDelete()
    viewModel.openForward()
    #expect(viewModel.state == MessageSelectionState())
  }

  @Test("drops what is no longer in the list, ends when nothing is left, and keeps the rest as is")
  func retains() {
    select(["a", "b", "c"])

    viewModel.retain([CodeUnitKey("a"), CodeUnitKey("b"), CodeUnitKey("c")])
    #expect(viewModel.state.selectedIds == ["a", "b", "c"])

    viewModel.retain([CodeUnitKey("b")])
    #expect(viewModel.state.selectedIds == ["b"])

    viewModel.retain([])
    #expect(!viewModel.state.isSelecting)
  }

  @Test("deletes for me the selected ids of the chat, ends selection, and says when one stays")
  func deleteForMe() async throws {
    repository.stub { $0.deleteForMe = { _, _ in DeleteForMeResult(removed: 1, kept: 1) } }
    var notices = viewModel.notices.makeAsyncIterator()
    select(["a", "b"])

    viewModel.deleteForMe()

    #expect(!viewModel.state.isSelecting)
    #expect(await notices.next() == .messageDeleteKept)
    #expect(repository.calls == [.deleteForMe(conversationId: "chat", messageIds: ["a", "b"])])
  }

  @Test("deletes for everyone quietly, and says so when it was refused or failed")
  func deleteForEveryone() async throws {
    var notices = viewModel.notices.makeAsyncIterator()

    select(["a"])
    viewModel.deleteForEveryone()
    #expect(await waitUntil { repository.calls.count == 1 })

    repository.stub { $0.deleteForEveryone = { _, _ in 0 } }
    select(["b"])
    viewModel.deleteForEveryone()
    #expect(await notices.next() == .messageDeleteEveryoneRefused)

    repository.stub { $0.deleteForEveryone = { _, _ in throw TestFailure("db") } }
    select(["c"])
    viewModel.deleteForEveryone()
    #expect(await notices.next() == .messageDeleteEveryoneRefused)
    #expect(repository.calls.count == 3)
  }

  @Test("does nothing when deleting with nothing selected, and keeps the ids out of its text")
  func nothingSelected() {
    viewModel.deleteForMe()
    viewModel.deleteForEveryone()
    viewModel.toggle("secret-id")

    #expect(repository.calls.isEmpty)
    #expect(!viewModel.state.description.contains("secret-id"))
  }
}
