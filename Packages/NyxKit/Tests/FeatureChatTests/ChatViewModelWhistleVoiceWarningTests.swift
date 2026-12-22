import Foundation
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import FeatureChat

/// The voice note in a whistle thread: "Write instead" stands beside the mic only there and only
/// while the draft is empty, and the first voice note started in any whistle is held back for a
/// warning that is shown once.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelWhistleVoiceWarningTests {
  nonisolated private static let ownDid = "did:peer:2.Ez6LSpWhistleSelf"
  nonisolated private static let threadDid = "did:peer:2.Ez6LSpThread"

  private let fixture = ChatFixture()

  /// What the repository of the flag keeps, in memory.
  private final class SeenFlag: WhistleVoiceWarningRepository {
    private let seen = OSAllocatedUnfairLock(initialState: false)
    func hasSeen() throws -> Bool { seen.withLock { $0 } }
    func markSeen() throws { seen.withLock { $0 = true } }
  }

  @Test(
    "should show the warning the first time a voice note is started in a whistle, and never again")
  func warnsOnce() async {
    fixture.whistleVoiceWarning = SeenFlag()
    let vm = await whistleViewModel()

    #expect(vm.holdsVoicePressForWarning())
    #expect(vm.state.showsVoiceWarningDialog)
    #expect(vm.state.isAnyModalShowing)

    vm.onVoiceWarningDismissed()
    #expect(!vm.state.showsVoiceWarningDialog)

    #expect(!vm.holdsVoicePressForWarning())
    #expect(!vm.state.showsVoiceWarningDialog)
  }

  @Test(
    "should remember the warning across whistles, as the flag is the app's and not the thread's")
  func warnsOncePerApp() async {
    let flag = SeenFlag()
    fixture.whistleVoiceWarning = flag
    let first = await whistleViewModel()
    #expect(first.holdsVoicePressForWarning())

    let second = ChatFixture()
    second.whistleVoiceWarning = flag
    second.whistleAttachments.stub {
      $0.observeSupport = { _ in TestStreams.of(ChatFixture.receives(.voice)) }
    }
    second.stubConversation(Self.whistle())
    let other = await second.appearedViewModel(open: 0)
    #expect(!other.holdsVoicePressForWarning())
  }

  @Test("should not hold a press back in a direct chat")
  func noWarningInDirectChat() async {
    fixture.whistleVoiceWarning = SeenFlag()
    let vm = await fixture.directViewModel()
    #expect(!vm.holdsVoicePressForWarning())
    #expect(!vm.state.showsVoiceWarningDialog)
  }

  private func whistleViewModel() async -> ChatViewModel {
    fixture.whistleAttachments.stub {
      $0.observeSupport = { _ in TestStreams.of(ChatFixture.receives(.voice)) }
    }
    fixture.stubConversation(Self.whistle())
    return await fixture.appearedViewModel(open: 0)
  }

  private nonisolated static func whistle() -> Conversation {
    var whistle = ChatFixture.testConversation()
    whistle.name = "Nyx Demo Desk"
    whistle.type = .whistle
    whistle.status = .active
    whistle.participants = [
      Participant(
        userId: ownDid, displayName: "Current User", avatarUrl: nil, role: .owner, joinedAt: 0,
        isCurrentUser: true),
      Participant(
        userId: threadDid, displayName: "Nyx Demo Desk", avatarUrl: nil, role: .member,
        joinedAt: 0, isCurrentUser: false),
    ]
    return whistle
  }
}
