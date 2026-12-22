import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import Testing

@testable import FeatureChat
@testable import NyxAppCore

/// The chat screen's slots as the composition root fills them (`AppShell.chatScreenSlots(_:)`,
/// `ChatWhistleSlots`): the status banner is NyxDesignSystem's `WhistleBanner` and the close
/// confirmation its `CloseWhistleConfirmationModal`, whose answers go to the chat's
/// `onCloseWhistleConfirmed()` and `onCloseWhistleDismissed()`, as nyx-android's `ChatScreen`
/// draws `ChatStatusBanner` and hands the modal `viewModel::onCloseWhistleConfirmed` and
/// `viewModel::onCloseWhistleDismissed`.
@MainActor
@Suite("ChatScreenSlots", .timeLimit(.minutes(1)))
struct ChatScreenSlotsTests {
  /// A conversation the chat shows, and what Android's `ChatScreen` draws for it.
  struct Case: Sendable, CustomTestStringConvertible {
    let type: ConversationType
    let status: ConversationStatus
    var wasRemovedFromGroup = false
    /// The banner `ChatStatusBanner.kt` draws: its message and whether its tone is ERROR.
    let banner: (key: L10nKey, isError: Bool)?
    /// Whether the menu offers "Close whistle", which raises the confirmation (`canCloseWhistle`).
    let canCloseWhistle: Bool

    var testDescription: String {
      "\(type) \(status)\(wasRemovedFromGroup ? " removed" : "")"
    }
  }

  nonisolated static let cases: [Case] = [
    Case(type: .direct, status: .active, banner: nil, canCloseWhistle: false),
    Case(type: .group, status: .active, banner: nil, canCloseWhistle: false),
    Case(type: .group, status: .closed, banner: (.groupLeftBanner, false), canCloseWhistle: false),
    Case(
      type: .group, status: .closed, wasRemovedFromGroup: true,
      banner: (.groupRemovedBanner, false), canCloseWhistle: false),
    Case(
      type: .whistle, status: .pending, banner: (.whistlesPendingBanner, false),
      canCloseWhistle: true),
    Case(type: .whistle, status: .active, banner: nil, canCloseWhistle: true),
    Case(
      type: .whistle, status: .closed, banner: (.whistlesClosedBanner, false),
      canCloseWhistle: false),
  ]

  @Test("should fill the status banner, the close confirmation and the camera of every chat")
  func slotsAreFilled() throws {
    let harness = try ContainerHarness()
    let shell = AppShell(container: harness.container)
    let chat = RecordingChat()

    let slots = shell.chatScreenSlots(chat)

    // Each was left empty before the wiring, which drew the banner as a plain line and never
    // showed the confirmation
    let banner = try #require(slots.statusBanner)
    let closeWhistle = try #require(slots.closeWhistleConfirmation)
    #expect(slots.camera != nil)
    // Drawing them answers nothing for the chat
    _ = banner(L10n.string(.whistlesClosedBanner), true, nil)
    _ = closeWhistle()
    #expect(chat.calls.isEmpty)
  }

  @Test("should hand the confirmation's Close to onCloseWhistleConfirmed, as Android's ChatScreen")
  func confirmClosesTheWhistle() throws {
    let harness = try ContainerHarness()
    let shell = AppShell(container: harness.container)
    let chat = RecordingChat()

    let answers = shell.chatCloseWhistleConfirmation(chat)
    answers.onConfirm()

    #expect(chat.calls == [.closeWhistleConfirmed])
  }

  @Test("should hand the confirmation's dismissals to onCloseWhistleDismissed, closing nothing")
  func dismissKeepsTheWhistle() throws {
    let harness = try ContainerHarness()
    let shell = AppShell(container: harness.container)
    let chat = RecordingChat()

    let answers = shell.chatCloseWhistleConfirmation(chat)
    answers.onDismiss()
    answers.onDismiss()

    #expect(chat.calls == [.closeWhistleDismissed, .closeWhistleDismissed])
  }

  @Test(
    "should draw the banner and offer the confirmation Android's ChatScreen does", arguments: cases)
  func eachChatGetsWhatAndroidShows(_ testCase: Case) {
    var conversation = Self.conversation()
    conversation.type = testCase.type
    conversation.status = testCase.status
    var state = ChatUiState(conversation: conversation)
    state.wasRemovedFromGroup = testCase.wasRemovedFromGroup

    // What the chat hands its status banner slot, and what the slot draws it with
    let content = ChatStatusBannerContent(state: state)
    let banner = content.map {
      ChatWhistleSlots.banner(message: $0.message)
    }

    let expected = testCase.banner.map {
      ChatWhistleSlots.Banner(message: L10n.string($0.key))
    }
    #expect(banner == expected)
    #expect(state.canCloseWhistle == testCase.canCloseWhistle)
  }

  /// A conversation with Alice, active and direct until a case says otherwise.
  private static func conversation() -> Conversation {
    Conversation(
      id: "conversation-1",
      name: nil,
      participants: [
        Participant(
          userId: "did:peer:2.Ez6LSpSelf", displayName: "Me", avatarUrl: nil, role: .owner,
          joinedAt: 0, isCurrentUser: true),
        Participant(
          userId: "did:peer:2.Ez6LSpAlice", displayName: "Alice Johnson", avatarUrl: nil,
          role: .member, joinedAt: 0, isCurrentUser: false),
      ],
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0,
      updatedAt: 0, type: .direct, status: .active, avatarUrl: nil)
  }
}
