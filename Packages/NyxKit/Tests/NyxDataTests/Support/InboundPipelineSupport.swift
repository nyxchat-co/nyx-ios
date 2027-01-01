import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxNetwork

/// The real inbound path of nyx-android's pipeline tests in `domain/websocket`: `WebSocketManager`,
/// `WebSocketRepositoryImpl`, and a `WebSocketInitializer` over them with the handlers and the
/// authentication state of `SocketSessionFakes`.
///
/// Navia is `FakeSocketNavia`, the packer `FakeFramePacker`, and the inbound journal a real
/// one in a database of its own. The socket is never opened: frames go in through
/// `WebSocketManager.onInboundFrame(_:generation:)`, and the connect the initializer makes goes to
/// `connectSocket`, as Android mocks the connect use case. The connection never authenticates, so
/// no sweep runs.
final class InboundPipelineFixture: Sendable {
  /// The DID this device faces the mediator with: what each ACK is sent from.
  static let serverFacingDID = "did:peer:2.EzServerFacingDid"
  static let mediatorDID = "did:peer:2.EzMediatorDid"
  static let typeAck = "https://didcomm.org/navia/1.0/ack"

  let fakes = SocketSessionFakes()
  let navia = FakeSocketNavia(generatedDID: "did:peer:2.EzMediatorFacingDid")
  let packer = FakeFramePacker()
  let connectSocket = FakeWebSocketRepository()
  let database: TestDatabase
  let manager: WebSocketManager
  let initializer: WebSocketInitializer

  /// A pipeline over a database of its own.
  convenience init() throws {
    try self.init(database: TestDatabase())
  }

  /// A pipeline over `database`, which another pipeline may have written: a second process
  /// opening the database the first one died on. With `ratchet`, peer frames are opened by it and
  /// a frame outside the ratchet is dropped unless its type goes bare.
  init(
    database: TestDatabase, ratchet: (any RatchetReceiving)? = nil,
    isBlockedPeer: (@Sendable (String) async -> Bool)? = nil
  ) throws {
    self.database = database
    let endpoint = try #require(
      MediatorEndpoint(webSocketURL: "wss://mediator.nyx.test/ws", mediatorDID: Self.mediatorDID))
    let manager = WebSocketManager(
      dialer: ClearnetMediatorDialer(connecting: IdleConnecting(), url: endpoint.webSocketURL),
      routeStore: MediatorRouteStore.chosen(),
      powSolver: FakePowSolver(), endpoint: endpoint, packer: packer,
      navia: navia,
      readSocketDID: { nil }, saveSocketDID: { _ in },
      mediatorDidRepository: FakeMediatorDidRepository(did: Self.serverFacingDID),
      inboxJournal: { InboxJournalRecorder(store: database.inboxJournal, maxAttempts: 5) },
      ackTracker: AckTracker(), controlCorrelator: ControlCorrelator(),
      lockDeadlineCheck: FakeLockDeadlineCheck(), keyGate: fakes.keyGate,
      isInForeground: { true }, deviceEpoch: FakeDeviceEpoch(), supersededState: FakeSuperseded(),
      buildNumber: 1, closedRefusal: NoClosedRefusal(), closedDestination: { _ in },
      ratchet: ratchet, isBlockedPeer: isBlockedPeer)
    self.manager = manager
    let repository = WebSocketRepositoryImpl(webSocketManager: manager)
    let fakes = fakes
    let sweeps = fakes.sweeps(over: repository)
    initializer = WebSocketInitializer(
      authStateManager: fakes.authStateManager,
      connectWebSocketUseCase: ConnectWebSocketUseCase(webSocketRepository: connectSocket),
      disconnectWebSocketUseCase: DisconnectWebSocketUseCase(
        webSocketRepository: connectSocket, receipts: fakes.receipts),
      webSocketRepository: repository,
      incomingInvitationHandler: { fakes.invitationHandler },
      incomingChatMessageHandler: { fakes.chatMessageHandler },
      incomingGroupMessageHandler: { fakes.groupMessageHandler },
      incomingWhistleMessageHandler: { fakes.whistleMessageHandler },
      incomingDeliveredReceiptHandler: { fakes.deliveredReceiptHandler },
      incomingAttachmentMessageHandler: { fakes.attachmentMessageHandler },
      incomingFetchStatusHandler: { fakes.fetchStatusHandler },
      incomingControlFrameHandler: { fakes.controlFrameHandler },
      retryFailedMessagesUseCase: { sweeps.retryFailedMessages },
      retryPendingGroupFramesUseCase: { sweeps.retryPendingGroupFrames },
      flushControlOutboxUseCase: { sweeps.flushControlOutbox },
      resumeUnconfirmedInviteAcceptsUseCase: { sweeps.resumeUnconfirmedInviteAccepts },
      readvertiseReceiveDidsUseCase: { sweeps.readvertiseReceiveDids },
      ratchetSessions: { fakes.ratchetSessions },
      syncPushRegistrationUseCase: {
        SyncPushRegistrationUseCase(repository: fakes.pushRegistration)
      },
      whistleSession: fakes.whistleSession,
      notificationPermissionPrompter: fakes.permissionPrompter)
  }

  deinit {
    initializer.cleanup()
  }

  /// Signs in and starts the initializer, and waits until it has registered its handlers and
  /// connected: Android's `advanceUntilIdle()` after the wiring.
  func start(sourceLocation: SourceLocation = #_sourceLocation) async throws {
    try await fakes.signIn()
    initializer.start()
    try #require(
      await waitUntil { self.connectSocket.calls.contains(.connect) },
      "the initializer did not connect", sourceLocation: sourceLocation)
  }

  /// Hands `frame` to the manager as the socket would, and waits until the inbound pipeline is
  /// idle: Android's `advanceUntilIdle()` after `onInboundFrame`.
  func receive(_ frame: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    manager.onInboundFrame(frame)
    try await waitForIdle(sourceLocation: sourceLocation)
  }

  /// Waits until the inbound pipeline is idle.
  func waitForIdle(sourceLocation: SourceLocation = #_sourceLocation) async throws {
    try #require(
      await waitUntil { self.manager.inboundBacklog == 0 },
      "\(manager.inboundBacklog) item(s) still in the pipeline", sourceLocation: sourceLocation)
  }

  /// What was packed, in order: the type of each envelope, with the ids an ACK names, as Android's
  /// tests write them (`type [id, ...]`).
  var packed: [String] {
    packer.calls.map { call in
      guard let envelope = try? JSONObject(parsing: call.plaintext) else { return "unreadable" }
      let type = envelope.optString("type", fallback: "")
      guard let ids = envelope.optJSONObject("body")?.optJSONArray("ids") else { return type }
      let names = (0..<ids.count).map { ids.optString($0, fallback: "") }
      return "\(type) [\(names.joined(separator: ", "))]"
    }
  }

  /// A mediator delivery frame carrying `payload` under `deliveryID`.
  static func delivery(_ deliveryID: String, _ payload: String) -> String {
    #"{"delivery_id":"\#(deliveryID)","json":"\#(payload)"}"#
  }

  /// A message as Navia unpacks it from `from` to `to`: only a frame whose sender it proved
  /// unpacks at all.
  static func message(
    _ id: String, type: String, body: String, from: String, to: String,
    createdTime: UInt64 = 1_750_000_000
  ) -> UnpackedMessage {
    UnpackedMessage(
      id: id, msgType: type, body: body, from: from, to: [to],
      createdTime: createdTime, expiresTime: createdTime + 86_400)
  }
}
