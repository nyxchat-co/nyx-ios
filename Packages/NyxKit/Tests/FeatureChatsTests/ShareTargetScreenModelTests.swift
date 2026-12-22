import NyxDesignSystem
import NyxDomain
import Testing

@testable import FeatureChats

/// What "Share to" draws from its state: nyx-android's `ShareTargetContentUiTest`, case for case,
/// under its names, as the screen's decisions: the branch of its `when` and the lines of its list.
/// The tap of a row is run through the app in `ShareToNyxUITests`.
@MainActor
@Suite
struct ShareTargetScreenModelTests {
  private func conversation(_ id: String, _ name: String, type: ConversationType = .group)
    -> Conversation
  {
    Conversation(
      id: id, name: name, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: type, status: .active, avatarUrl: nil)
  }

  @Test("should hand the tapped conversation to the caller")
  func listsARowPerConversation() {
    let targets = ShareTargets(
      chats: [conversation("a", "Family"), conversation("b", "Work")], whistles: [])

    let entries = ShareTargetContent.entries(targets)

    #expect(entries.map(\.id) == ["chat-a", "chat-b"])
    #expect(!entries.contains(.whistlesHeading), "no whistles, no heading")
    #expect(
      ShareTargetContent.Path(ShareTargetUiState(isLoading: false, targets: targets)) == .targets)
  }

  @Test("should list the note to self first")
  func noteFirst() {
    let note = Conversation.noteToSelf()
    let family = conversation("a", "Family")

    let entries = ShareTargetContent.entries(
      ShareTargets(chats: [family], whistles: [], note: note))

    #expect(entries == [.note(note), .target(family)])
  }

  @Test("should list whistles under their own heading")
  func whistlesUnderTheirHeading() {
    let family = conversation("a", "Family")
    let daily = conversation("w", "Daily Post", type: .whistle)

    let entries = ShareTargetContent.entries(ShareTargets(chats: [family], whistles: [daily]))

    #expect(entries == [.target(family), .whistlesHeading, .target(daily)])
  }

  @Test("should say so when no conversation can take a share")
  func noTargets() {
    let state = ShareTargetUiState(isLoading: false)

    #expect(ShareTargetContent.Path(state) == .noTargets)
  }

  @Test("should say so when the search finds nothing")
  func searchFindsNothing() {
    let state = ShareTargetUiState(isLoading: false, query: "zzz")

    #expect(ShareTargetContent.Path(state) == .searchEmpty)
    #expect(
      ShareTargetContent.Path(ShareTargetUiState(isLoading: false, query: "  ")) == .noTargets)
  }

  @Test("the list shows the spinner while it loads, whatever else the state holds")
  func loading() {
    #expect(ShareTargetContent.Path(ShareTargetUiState()) == .loading)
    #expect(ShareTargetContent.Path(ShareTargetUiState(isLoading: true, query: "x")) == .loading)
  }

  @Test("the screen's text styles are the ones Compose resolves for its Text")
  func textStyles() {
    #expect(ShareTextStyles.title.fontSize == .ui(24))
    #expect(ShareTextStyles.title.letterSpacing == .ui(-1.2))
    #expect(ShareTextStyles.emptyTitle.fontSize == .ui(18))
    #expect(ShareTextStyles.emptySubtitle.fontSize == .ui(14))
    #expect(ShareTextStyles.heading.fontSize == .ui(14))
  }
}
