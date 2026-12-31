import NyxDomain
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureChats
@testable import FeatureSettings
@testable import FeatureWhistles
@testable import NyxAppCore

@MainActor
struct TabHeadersAlikeTests {
  private func conversations(_ type: ConversationType) -> [Conversation] {
    (0..<30).map {
      Conversation(
        id: "c\($0)", name: "Chat \($0)", participants: [], lastMessage: nil, unreadCount: 0,
        isPinned: false, createdAt: 0, updatedAt: 0, type: type, status: .active, avatarUrl: nil)
    }
  }

  private func callLog() -> [CallLogRow] {
    (0..<30).map { index in
      CallLogRow(
        entry: CallLogEntry(
          callID: "call-\(index)", conversationID: "c", direction: .incoming, media: [.audio],
          outcome: .answered, createdAt: 0, connectedAt: nil, endedAt: nil),
        displayName: "Ana", isCallable: true)
    }
  }

  /// The title's first letter, a capital, from its top to its foot.
  private func capital(_ tab: TabScreenHost) -> ClosedRange<Int> {
    guard var letter = tab.inkRun(leading: 23, trailing: 40, below: 59) else { return 0...0 }
    // An S is open for a few rows on one side of this column
    while let next = tab.inkRun(leading: 23, trailing: 40, below: letter.upperBound + 1),
      next.lowerBound - letter.upperBound <= 6
    {
      letter = letter.lowerBound...next.upperBound
    }
    return letter
  }

  /// The same place and height, but for the point a round letter overshoots a flat one by.
  private func alike(_ one: ClosedRange<Int>, _ other: ClosedRange<Int>) -> Bool {
    abs(one.lowerBound - other.lowerBound) <= 1 && abs(one.upperBound - other.upperBound) <= 1
  }

  @Test("the four tabs draw their titles at one size in one place, at the top and once scrolled")
  func titlesAlike() async {
    var calls = RecordingCalls()
    calls.log = callLog()
    let viewModel = CallsViewModel(calls: calls)
    await viewModel.observe()
    let chats = ChatsUiState(
      filteredConversations: conversations(.direct), directMessageCount: 30, groupCount: 1,
      isLoadingUser: false)
    let whistles = WhistlesUiState(filteredWhistles: conversations(.whistle))
    let settings = SettingsUiState(isLoading: false, displayName: "Mark Anderson")

    let tabs: [(name: String, host: TabScreenHost)] = [
      (
        "Chats",
        TabScreenHost(
          ChatsStateView(state: chats, bottomContentPadding: 80, actions: .init()),
          statusBar: true)
      ),
      ("Calls", TabScreenHost(CallsScreen(viewModel: viewModel), statusBar: true)),
      (
        "Whistles",
        TabScreenHost(
          WhistlesContent(state: whistles, bottomContentPadding: 80, actions: .init()),
          statusBar: true)
      ),
      (
        "Settings",
        TabScreenHost(
          SettingsStateView(
            state: settings, reminder: BackupReminderUiState(), bottomContentPadding: 80,
            actions: .init()),
          statusBar: true)
      ),
    ]
    let large = capital(tabs[0].host)
    for tab in tabs {
      let drawn = capital(tab.host)
      #expect(alike(drawn, large), "\(tab.name) at the top: \(drawn), Chats \(large)")
    }

    for tab in tabs { tab.host.scroll(to: tab.host.scrolled + 300) }
    let small = capital(tabs[0].host)
    #expect(small.count < large.count - 5)
    for tab in tabs {
      let drawn = capital(tab.host)
      #expect(alike(drawn, small), "\(tab.name) once scrolled: \(drawn), Chats \(small)")
    }
  }
}
