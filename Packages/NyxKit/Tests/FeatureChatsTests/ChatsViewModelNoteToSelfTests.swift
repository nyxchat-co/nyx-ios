import NyxDesignSystem
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import FeatureChats
@testable import NyxDomain

/// The note to self on the chat list: nyx-android's `ChatsViewModelNoteToSelfTest`. Its row is
/// pinned above the unfiltered list, a stand-in until the first open creates it, and a tap opens
/// its chat.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatsViewModelNoteToSelfTests {
  private let fixture = ChatsFixture()

  private nonisolated static let note = Conversation.noteToSelf(id: "note-1", updatedAt: 5)

  @Test("should pin a stand-in above the list before the note exists, and keep it out of the rows")
  func standIn() async {
    let viewModel = await fixture.loadedViewModel()

    #expect(viewModel.state.noteToSelf?.id == Conversation.noteToSelfStandInId)
    #expect(!viewModel.state.noteToSelfExists)
    #expect(!viewModel.state.filteredConversations.contains { $0.isNoteToSelf })
  }

  @Test("should pin the stored note, and count it, but not among the filtered rows")
  func storedNote() async {
    fixture.stubConversations(ChatsTestData.testConversations + [Self.note])
    let viewModel = await fixture.loadedViewModel()

    #expect(viewModel.state.noteToSelf?.id == "note-1")
    #expect(viewModel.state.noteToSelfExists)
    #expect(!viewModel.state.filteredConversations.contains { $0.isNoteToSelf })
    #expect(
      viewModel.state.totalConversationCount == ChatsTestData.testConversations.count + 1)
  }

  @Test("should not pin the note while searching or under a filter")
  func notPinned() async {
    let viewModel = await fixture.loadedViewModel()

    viewModel.onFilterSelected(.groups)
    await advanceUntilIdle(viewModel, clock: fixture.clock)
    #expect(viewModel.state.noteToSelf == nil)

    viewModel.onFilterSelected(.all)
    viewModel.onSearchActivated()
    await advanceUntilIdle(viewModel, clock: fixture.clock)
    #expect(viewModel.state.noteToSelf == nil)
  }

  @Test("should create the note on the tap and open its chat")
  func tapOpens() async {
    fixture.messageRepository.stub { $0.getOrCreateNoteToSelf = { Self.note } }
    var viewModel: ChatsViewModel? = await fixture.loadedViewModel()
    let log = ChatsEventLog(viewModel!)

    viewModel!.onNoteToSelfClicked()
    await advanceUntilIdle(viewModel!, clock: fixture.clock)
    viewModel = nil

    #expect(await log.waitForEnd())
    #expect(log.events == [.newConversation(.noteToSelf(conversationId: "note-1"))])
  }

  @Test("should open nothing when the note cannot be created, and try again on the next tap")
  func failureThenRetry() async {
    let attempts = OSAllocatedUnfairLock(initialState: 0)
    fixture.messageRepository.stub {
      $0.getOrCreateNoteToSelf = {
        if attempts.withLock({
          $0 += 1
          return $0
        }) == 1 {
          throw TestFailure("disk full")
        }
        return Self.note
      }
    }
    var viewModel: ChatsViewModel? = await fixture.loadedViewModel()
    let log = ChatsEventLog(viewModel!)

    viewModel!.onNoteToSelfClicked()
    await advanceUntilIdle(viewModel!, clock: fixture.clock)
    viewModel!.onNoteToSelfClicked()
    await advanceUntilIdle(viewModel!, clock: fixture.clock)
    viewModel = nil

    #expect(await log.waitForEnd())
    #expect(log.events == [.newConversation(.noteToSelf(conversationId: "note-1"))])
  }
}
