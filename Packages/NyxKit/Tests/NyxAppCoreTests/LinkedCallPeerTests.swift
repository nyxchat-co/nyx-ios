import Foundation
import NyxData
import NyxDomain
import NyxPersistence
import NyxSecurity
import NyxTestSupport
import Testing

@testable import NyxAppCore
@testable import NyxCall

/// The peer of a call on a linked device carries the DID this device speaks as, through the
/// shipping container: the chat itself names the main device's.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LinkedCallPeerTests {
  private static let chat = "c1"
  private static let root = "did:peer:2.EzOurRoot"
  private static let seat = "did:peer:2.EzOurSeat"
  private static let theirs = "did:peer:2.EzTheirs"

  @Test("a call's peer is resolved with our own DID, and with none nothing of a call goes")
  func peerCarriesOurDid() async throws {
    let harness = try ContainerHarness()
    try harness.makeDatabase()
    let container = harness.container
    let manager = container.authenticationStateManager
    manager.setSetupCompletedState(true)
    container.keyGate.load(.testKeys())
    try await manager.onLoginSuccess()
    _ = container.singles.value("callKitSystem") {
      CallKitSystem(
        provider: QuietProvider(configuration: CallKitSystem.configuration()),
        controller: QuietCallController())
    }
    let session = container.session()
    try await session.conversationStore.insertConversation(
      ConversationMapper.toEntity(
        Conversation(
          id: Self.chat, name: "Ana",
          participants: [
            Participant(
              userId: Self.root, displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
              isCurrentUser: true),
            Participant(
              userId: Self.theirs, displayName: "Ana", avatarUrl: nil, role: .member, joinedAt: 0,
              isCurrentUser: false),
          ], lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0, updatedAt: 0,
          type: .direct, status: .active, avatarUrl: nil)))
    try await session.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "ours",
        linkPeerDid: "peer"))
    try await session.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: Self.root, deviceDid: Self.seat, ik: Data(repeating: 1, count: 32),
        thisDevice: true))
    let store = SessionCallStoreAdapter(
      store: { session.callStore },
      devices: SessionCallDevices(directory: { session.deviceDirectory }))

    let placed = try await store.callPeer(conversationID: Self.chat)
    let rung = await container.callsService.peer(from: Self.theirs, to: Self.seat)

    #expect(placed?.ourDid == Self.root)
    #expect(placed?.wireDid == Self.seat)
    #expect(rung?.ourDid == Self.root)
    #expect(rung?.wireDid == Self.seat)

    // The call button places the call as that DID too
    let calls = CallsService(
      controller: container.callController, signaling: container.callSignaling,
      store: { session.callStore },
      devices: SessionCallDevices(directory: { session.deviceDirectory }),
      torForAll: { AsyncStream { $0.yield(false) } }, chats: { session.chatSetups },
      isMailbox: { _ in true })
    await container.callController.handle(.sessionUsable(true))
    await calls.start(conversationID: Self.chat, media: [.audio], warned: true)

    #expect(await container.callController.state.peer?.wireDid == Self.seat)
    await container.callController.handle(.hangUp)

    // A block that came by sync: the device refuses the call itself
    try await session.conversationStore.setBlocked(conversationId: Self.chat, blocked: true)

    #expect(await container.callsService.peer(from: Self.theirs, to: Self.seat) == nil)
    #expect(await container.callsService.isBlocked(from: Self.theirs, to: Self.seat))
    try await session.conversationStore.setBlocked(conversationId: Self.chat, blocked: false)

    // The main device moved the root and the chat does not name the new one yet
    try await session.deviceStore.moveRoot(from: Self.root, to: "did:peer:2.EzMoved")

    #expect(try await store.callPeer(conversationID: Self.chat) == nil)

    #expect(manager.onLocked())
    try #require(await waitUntil { !manager.isAuthenticated })
    try session.database.close()
  }
}
