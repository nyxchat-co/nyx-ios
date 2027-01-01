import AVFoundation
import Foundation
import NyxDesignSystem
import NyxDomain
import NyxProtocol
import NyxTestSupport

@testable import FeatureAttachmentViewer

/// What an `AttachmentViewerViewModel` takes, stubbed as nyx-android's
/// `AttachmentViewerViewModelTest` stubs its mocks: a direct conversation with Alice Johnson, whose
/// messages a test pushes (`messages`, Android's `MutableStateFlow`). Android's mocked player use
/// cases are the real ones over `playback`, and each player the view model opens is driven through
/// a `FakeAttachmentMediaPlayer` (`mediaPlayers`). The playback's progress sleeps on a `TestClock`,
/// so nothing waits in real time.
@MainActor
final class AttachmentViewerFixture {
  nonisolated static let conversationId = "conversation-1"
  nonisolated static let attachmentId = "item-1"
  nonisolated static let ownDid = "did:peer:2.Ez6LSpSelf"
  nonisolated static let peerDid = "did:peer:2.Ez6LSpAlice"

  let messages = SupportFeed<[Message]>([])
  let messageRepository = FakeMessageRepository()
  let getConversationById = StubUseCase<String, AsyncThrowingStream<Conversation?, any Error>>(
    answer: { _ in TestStreams.of(AttachmentViewerFixture.conversation()) })
  let downloadAttachment = StubUseCase<DownloadAttachmentParams, Bool>(true)
  let exportAttachment = StubUseCase<ExportAttachmentRequest, ExportAttachmentResult>(
    .offered(options: ExportOptions(actions: [], warning: .none)))
  let openViewOnce = StubUseCase<String, Bool>(true)
  let consumeViewOnce = StubUseCase<String, Void>(())
  let messageDeletion = FakeMessageDeletionRepository()
  let chatSetups = StubChatSetups()
  let playback = FakeAttachmentPlaybackRepository()
  let errorHandler = RecordingErrorHandler()
  let clock = TestClock()
  let chatRequests = ViewerChatRequests()

  /// The players the view model drove, one per item it opened, in order.
  private(set) var mediaPlayers: [FakeAttachmentMediaPlayer] = []

  /// The use case the view model reads its item through, over `messageRepository`.
  var getChatMessages: GetChatMessagesUseCase {
    GetChatMessagesUseCase(messageRepository: messageRepository)
  }

  /// The calls the view model made to read the message that holds its item.
  var holdingAttachmentCalls: [FakeMessageRepository.Call] {
    messageRepository.calls.filter {
      if case .getMessageHoldingAttachment = $0 { return true }
      return false
    }
  }

  init() {
    // The message that holds the item, whatever its age: Android's `holdingAttachment` stub maps
    // the messages a test pushes to the one that holds the asked-for item
    let messages = messages
    messageRepository.stub {
      $0.getMessageHoldingAttachment = { _, attachmentId in
        mapStream(messages.stream()) { list in
          list.first { message in message.attachments.contains { $0.id == attachmentId } }
        }
      }
    }
  }

  /// The conversation answers as `type`, its messages as `messages` from now on.
  func givenConversation(_ messages: [Message], type: ConversationType = .direct) {
    var typed = Self.conversation()
    typed.type = type
    let conversation = typed
    getConversationById.stub(answer: { _ in TestStreams.of(conversation) })
    self.messages.value = messages
  }

  func makeViewModel(
    conversationId: String = AttachmentViewerFixture.conversationId,
    attachmentId: String = AttachmentViewerFixture.attachmentId,
    origin: AttachmentViewerOrigin = .gallery
  ) -> AttachmentViewerViewModel {
    AttachmentViewerViewModel(
      conversationId: conversationId,
      attachmentId: attachmentId,
      origin: origin,
      getChatMessagesUseCase: getChatMessages,
      getConversationByIdUseCase: getConversationById,
      downloadAttachmentUseCase: downloadAttachment,
      exportAttachmentUseCase: exportAttachment,
      openAttachmentPlayerUseCase: OpenAttachmentPlayerUseCase(playback: playback),
      closeAttachmentPlayerUseCase: CloseAttachmentPlayerUseCase(playback: playback),
      openViewOnceUseCase: openViewOnce,
      consumeViewOnceUseCase: consumeViewOnce,
      deleteMessagesUseCase: DeleteMessagesUseCase(
        repository: messageDeletion,
        flush: FlushControlOutboxUseCase(repository: FakeControlOutboxRepository())),
      observeChatSetup: ObserveChatSetupUseCase(directory: chatSetups),
      makeMediaPlayer: { [unowned self] player in
        let driven = FakeAttachmentMediaPlayer(player: player)
        mediaPlayers.append(driven)
        return driven
      },
      clock: clock,
      chatRequests: chatRequests,
      globalErrorHandler: errorHandler)
  }

  nonisolated static func message(_ attachment: Attachment, senderId: String = peerDid) -> Message {
    message([attachment], senderId: senderId)
  }

  /// A message with `attachments`, as an album is sent.
  nonisolated static func message(
    _ attachments: [Attachment], id: String = "message-1", senderId: String = peerDid
  ) -> Message {
    Message(
      id: id, conversationId: conversationId, senderId: senderId, content: "",
      timestamp: 1_000, status: .delivered, type: .image, attachments: attachments)
  }

  nonisolated static func attachment(
    _ kind: AttachmentKind, _ state: TransferState, mediaType: String = "image/jpeg",
    transferred: Int64 = 0, id: String = attachmentId, index: Int = 0
  ) -> Attachment {
    Attachment(
      id: id, index: index, kind: kind, mediaType: mediaType, sniffedType: nil, filename: nil,
      size: 1_000, width: 1600, height: 900, durationMs: 5_000, transferState: state,
      transferredBytes: transferred, peerFetchState: nil)
  }

  nonisolated static func conversation() -> Conversation {
    Conversation(
      id: conversationId,
      name: nil,
      participants: [
        Participant(
          userId: ownDid, displayName: "Me", avatarUrl: nil, role: .owner, joinedAt: 0,
          isCurrentUser: true),
        Participant(
          userId: peerDid, displayName: "Alice Johnson", avatarUrl: nil, role: .member,
          joinedAt: 0, isCurrentUser: false),
      ],
      lastMessage: nil,
      unreadCount: 0,
      isPinned: false,
      createdAt: 0,
      updatedAt: 0,
      type: .direct,
      status: .active,
      avatarUrl: nil
    )
  }
}
