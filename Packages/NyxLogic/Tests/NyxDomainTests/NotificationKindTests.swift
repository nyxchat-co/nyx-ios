import Testing

@testable import NyxDomain

/// Which notification kind an arrival posts: a hidden conversation never says "whistle".
/// Nyx-android's `NotificationKindsTest`.
struct NotificationKindTests {
  @Test("should post the whistle kind for a whistle and the chat kind for every other type")
  func visible() {
    #expect(NotificationKind.of(type: .whistle, isHidden: false) == .whistle)
    #expect(NotificationKind.of(type: .direct, isHidden: false) == .chat)
    #expect(NotificationKind.of(type: .group, isHidden: false) == .chat)
  }

  @Test("should post the chat kind for a hidden conversation whatever its type")
  func hidden() {
    for type in ConversationType.allCases {
      #expect(NotificationKind.of(type: type, isHidden: true) == .chat, "\(type)")
    }
  }
}
