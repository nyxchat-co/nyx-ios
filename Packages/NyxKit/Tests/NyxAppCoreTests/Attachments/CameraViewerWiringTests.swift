import AVFoundation
import FeatureAttachmentViewer
import FeatureCamera
import Foundation
import NyxDesignSystem
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxAppCore

/// The chat's in-app camera as the composition root wires it (`ChatCamera`): what it hands back
/// goes to the chat's camera members, as nyx-android's `ChatScreen` hands `PhotoCaptureScreen`
/// the view model's methods, over the app's one microphone grant and a camera of its own each
/// time it opens.
@MainActor
@Suite("ChatCamera", .timeLimit(.minutes(1)))
struct ChatCameraTests {
  @Test("should hand each of the camera's results to the chat member Android's ChatScreen does")
  func actionsGoToTheChat() async throws {
    let chat = RecordingChat()
    let target = CameraVideoTarget(sourceUri: "file:///tmp/v1.mp4", filePath: "/tmp/v1.mp4")
    chat.newVideo = .success(target)
    let actions = ChatCamera.actions(for: chat)

    actions.onCaptured(Data([1, 2, 3]), 90)
    actions.onClose()
    let made = try await actions.newVideoTarget()
    actions.onVideoRecorded("file:///tmp/v1.mp4")
    actions.onVideoDiscarded("file:///tmp/v2.mp4")

    #expect(
      chat.calls == [
        .photoCaptured(jpeg: Data([1, 2, 3]), rotationDegrees: 90),
        .cameraClosed,
        .newCameraVideo,
        .videoRecorded(sourceUri: "file:///tmp/v1.mp4"),
        .videoDiscarded(sourceUri: "file:///tmp/v2.mp4"),
      ])
    #expect(made?.sourceUri == target.sourceUri)
    #expect(made?.filePath == target.filePath)
  }

  @Test("should hand the camera no video file when the chat makes none, and pass a cancel on")
  func newVideoTargetEnds() async throws {
    let chat = RecordingChat()
    let actions = ChatCamera.actions(for: chat)

    chat.newVideo = .success(nil)
    #expect(try await actions.newVideoTarget() == nil)
    chat.newVideo = .failure(CancellationError())
    await #expect(throws: CancellationError.self) { try await actions.newVideoTarget() }
    #expect(chat.calls == [.newCameraVideo, .newCameraVideo])
  }

  @Test("should give the camera the app's one mic grant, a camera of its own each time it opens")
  func appSingles() throws {
    let harness = try ContainerHarness()
    let container = harness.container
    let shell = AppShell(container: container)

    let camera = shell.chatCamera
    let first = camera.makeCamera()
    let second = camera.makeCamera()

    #expect(camera.microphone === container.microphonePermission)
    #expect(shell.chatCamera.microphone === camera.microphone)
    #expect(first is AVCaptureCamera)
    #expect(first !== second)
    // The chat draws the camera in its slot, which was left empty before the wiring
    #expect(shell.chatScreenSlots(RecordingChat()).camera != nil)
  }

  @Test("should draw the camera with the chat's videos as they are then, its results to that chat")
  func slotFollowsTheChat() throws {
    let harness = try ContainerHarness()
    let shell = AppShell(container: harness.container)
    let chat = RecordingChat()
    let inputs = shell.chatCameraInputs(chat)

    #expect(!inputs().videoEnabled)
    chat.offersVideo = true
    #expect(inputs().videoEnabled)
    chat.offersVideo = false
    #expect(!inputs().videoEnabled)

    let first = inputs()
    let second = inputs()
    #expect(first.camera is AVCaptureCamera)
    #expect(first.camera !== second.camera)
    first.actions.onCaptured(Data([1, 2, 3]), 90)
    second.actions.onClose()
    #expect(
      chat.calls == [.photoCaptured(jpeg: Data([1, 2, 3]), rotationDegrees: 90), .cameraClosed])
  }
}

/// The app lock as the screens it leaves mounted beneath the login read it: `AppShell.isAppLocked`,
/// which `DestinationView` hands the attachment viewer and the QR scanner, and the chat's camera
/// slot, which draws the in-app camera with it, so the camera closes on it. Driven through the real
/// session manager, as the PIN and the lock drive it.
@MainActor
@Suite("ScreenLock", .serialized, .timeLimit(.minutes(1)))
struct ScreenLockTests {
  @Test("should draw the camera locked, as the shell reads it, until a PIN and from the lock on")
  func followsTheSession() async throws {
    let harness = try ContainerHarness()
    try harness.makeDatabase()
    let container = harness.container
    let authentication = container.authenticationStateManager
    authentication.setSetupCompletedState(true)
    let shell = AppShell(container: container)
    let camera = shell.chatCameraInputs(RecordingChat())
    shell.start()
    await settle()
    #expect(shell.isAppLocked)
    #expect(camera().isAppLocked)

    // The PIN's unlock loads the keys, and its session start opens the database with them
    container.keyGate.load(.testKeys())
    defer { container.keyGate.close() }
    try await authentication.onLoginSuccess()
    #expect(await waitUntil { !shell.isAppLocked })
    #expect(!camera().isAppLocked)

    #expect(authentication.onLocked())
    #expect(await waitUntil { shell.isAppLocked })
    #expect(camera().isAppLocked)
  }
}

/// The attachment viewer as the composition root wires it: its view model over the session's
/// messages and the app's one playback repository, whose players the app lock releases, kept as
/// long as its back stack entry and cleared, its player closed, when the entry goes (the header's
/// back, the edge swipe, the lock's navigation to the login), as Android's `onCleared()` runs when
/// the `NavBackStackEntry` is popped.
@MainActor
@Suite("AttachmentViewerWiring", .timeLimit(.minutes(1)))
struct AttachmentViewerWiringTests {
  static let conversationId = "conversation-1"
  static let attachmentId = "item-1"

  /// How the viewer's entry leaves the stack.
  enum Leave: CaseIterable, Sendable {
    /// The header's back, through the view model's event.
    case back
    /// The system's edge swipe, which shortens the navigation path.
    case swipe
  }

  @Test("should play the viewer's video through the app's one players, which the lock releases")
  func playsThroughTheAppsPlayers() async throws {
    let harness = try ContainerHarness()
    let container = harness.container
    let shell = AppShell(container: container)
    let viewModel = Self.viewModel(shell)
    defer { viewModel.clear() }

    viewModel.onAppear()
    #expect(await waitUntil { viewModel.state.player != nil })
    let player = try #require(viewModel.state.player?.player)
    #expect(player.currentItem != nil)

    // The app lock's cleanup of the transfers, the players and the caches
    container.transferLockCleanup.onLocked()

    #expect(player.currentItem == nil)
  }

  @Test("should clear the viewer and close its player when the lock clears the stack to the login")
  func lockClosesTheViewer() async throws {
    let harness = try ContainerHarness()
    let shell = AppShell(container: harness.container)
    let (viewModel, media) = try await Self.openViewer(shell)

    shell.container.navigationHandler.send(ScreenNavigation.locked)
    #expect(await waitUntil { shell.router.stack?.current?.destination == .login })

    #expect(shell.router.stack?.screenRoutes == [Destinations.login])
    #expect(media.count(.removeListener) == 1)
    #expect(media.player.currentItem == nil)
    #expect(viewModel.state.player == nil)
    #expect(shell.router.screens.count == 0)
  }

  @Test(
    "should clear the viewer and close its player when it leaves by its back or the edge swipe",
    arguments: Leave.allCases)
  func leaveClosesTheViewer(_ leave: Leave) async throws {
    let harness = try ContainerHarness()
    let shell = AppShell(container: harness.container)
    let router = shell.router
    let (viewModel, media) = try await Self.openViewer(shell)

    switch leave {
    case .back:
      var events = viewModel.events.makeAsyncIterator()
      viewModel.navigateBack()
      let event = try #require(await events.next())
      shell.container.navigationHandler.send(ScreenNavigation.attachmentViewer(event))
      #expect(await waitUntil { router.stack?.entries.count == 2 })
    case .swipe:
      router.path = Array(router.path.dropLast())
    }

    #expect(
      router.stack?.current?.destination
        == .chat(conversationId: Self.conversationId, messageId: nil))
    #expect(media.count(.removeListener) == 1)
    #expect(media.player.currentItem == nil)
    #expect(viewModel.state.player == nil)
    #expect(shell.router.screens.count == 0)
  }

  /// The chat list, the chat and its viewer on the stack, the viewer's view model kept by its
  /// entry and playing its video through a player the test drives.
  private static func openViewer(_ shell: AppShell) async throws -> (
    AttachmentViewerViewModel, FakeAttachmentMediaPlayer
  ) {
    let router = shell.router
    router.start()
    router.setStartDestination(Destinations.home)
    let navigation = shell.container.navigationHandler
    navigation.send(ScreenNavigation.openChat(conversationId))
    navigation.send(
      ScreenNavigation.chat(
        .openAttachmentViewer(conversationId: conversationId, attachmentId: attachmentId)))
    #expect(await waitUntil { router.eventsApplied == 2 })
    let entry = try #require(router.stack?.current)
    try #require(
      entry.destination
        == .attachmentViewer(
          conversationId: conversationId, attachmentId: attachmentId, origin: .chat))

    let viewModel = shell.screen(entry) { Self.viewModel(shell) }
    #expect(shell.screen(entry) { Self.viewModel(shell) } === viewModel)
    #expect(shell.router.screens.count == 1)
    viewModel.onAppear()
    #expect(await waitUntil { viewModel.state.player != nil })
    let media = try #require(viewModel.state.player as? FakeAttachmentMediaPlayer)
    return (viewModel, media)
  }

  /// The shell's viewer of the received video, over messages that hold it, each player it opens
  /// driven through a `FakeAttachmentMediaPlayer`.
  private static func viewModel(_ shell: AppShell) -> AttachmentViewerViewModel {
    shell.attachmentViewerViewModel(
      conversationId: conversationId, attachmentId: attachmentId, origin: .chat,
      messages: messages(),
      openViewOnce: StubUseCase<String, Bool>(true),
      consumeViewOnce: StubUseCase<String, Void>(()),
      deleteMessages: DeleteMessagesUseCase(
        repository: FakeMessageDeletionRepository(),
        flush: FlushControlOutboxUseCase(repository: FakeControlOutboxRepository())),
      chatSetups: StubChatSetups(),
      makeMediaPlayer: { FakeAttachmentMediaPlayer(player: $0) })
  }

  /// The session's messages: a direct conversation with one received video that is here.
  private static func messages() -> FakeMessageRepository {
    let conversation = Conversation(
      id: conversationId,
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
    let video = Attachment(
      id: attachmentId, index: 0, kind: .video, mediaType: "video/mp4", sniffedType: nil,
      filename: nil, size: 1_000, width: 1280, height: 720, durationMs: 5_000,
      transferState: .available, transferredBytes: 1_000, peerFetchState: nil)
    let message = Message(
      id: "message-1", conversationId: conversationId, senderId: "did:peer:2.Ez6LSpAlice",
      content: "", timestamp: 1_000, status: .delivered, type: .image, attachments: [video])
    let repository = FakeMessageRepository()
    repository.stub {
      $0.getConversationsIncludingHidden = { TestStreams.of([conversation]) }
      $0.getMessageHoldingAttachment = { _, _ in TestStreams.of(message) }
    }
    return repository
  }
}
