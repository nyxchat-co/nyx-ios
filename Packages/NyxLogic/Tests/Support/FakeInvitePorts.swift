import CoreGraphics
import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import os

// In-memory fakes of the repositories and ports the invite and group domain takes beside the chat
// ones. Each records its calls in `calls` and answers with its stubs in `Stubs`, which a test
// replaces through `stub(_:)`.

// MARK: - InviteRepository

/// An in-memory `InviteRepository`.
///
/// An unstubbed lookup finds nothing, an unstubbed `AppResult` or `Result` member fails naming the
/// member, an unstubbed accept fails, and an unstubbed resume commits nothing. `unconfirmedAccepts`
/// is hot, as the repository's is: each access registers a stream that sees what `emitUnconfirmed()`
/// sends from then on, the cues it has not taken yet merged into one.
public final class FakeInviteRepository: InviteRepository {
  public enum Call: Hashable, Sendable {
    case generateInviteLink(contactName: String)
    case acceptInvitation(AcceptInvitationRequest)
    case resumeUnconfirmedAccepts
    case sendAuthMessage(myDid: String, contactDid: String)
    case sendInviteMessage(
      myDid: String, contactDid: String, nonce: String, contactName: String, keys: InviteKeys,
      kem: Data? = nil, note: String? = nil)
    case fetchKnownTags(codeDid: String, nonce: String, via: String)
    case markExported(nonce: String)
    case findPendingConnection(nonce: String)
    case deletePendingConnection(nonce: String)
    case pendingInviteDids
    case parkMerge(ourDid: String, peerDid: String, oldChatId: String)
    case sweepExpiredInvites
    case dropUnansweredInvites(since: Int64)
    case storePendingInvitation(ConnectionInvitation)
    case observePendingInvitations
    case removePendingInvitation(inviteId: String, senderDid: String)
    case createInviteCode
    case revokeShownInviteCode
    case recordCodeRequest(nonce: String, senderDid: String, note: String?)
    case declineCodeRequest(nonce: String)
    case takeInviteCode(via: String, claim: Data)
    case withdrawInviteDid(String)
  }

  public struct Stubs: Sendable {
    public var generateInviteLink: @Sendable (_ contactName: String) async -> AppResult<String> = {
      _ in .error(AppError.generalError(message: "generateInviteLink is not stubbed"))
    }
    public var acceptInvitation:
      @Sendable (AcceptInvitationRequest) async throws -> AcceptInvitationResult = { _ in
        .failed(message: "acceptInvitation is not stubbed")
      }
    public var resumeUnconfirmedAccepts:
      @Sendable (_ onCommitted: @escaping @Sendable (String) -> Void) async throws -> Int = { _ in 0
      }
    public var sendAuthMessage:
      @Sendable (_ myDid: String, _ contactDid: String) async -> Result<String, any Error> = {
        _, _ in .failure(TestFailure("sendAuthMessage is not stubbed"))
      }
    public var sendInviteMessage:
      @Sendable (
        _ myDid: String, _ contactDid: String, _ nonce: String, _ contactName: String,
        _ keys: InviteKeys
      ) async -> Result<String, any Error> = { _, _, _, _, _ in
        .failure(TestFailure("sendInviteMessage is not stubbed"))
      }
    public var fetchKnownTags:
      @Sendable (_ codeDid: String, _ nonce: String, _ via: String) async -> KnownTags? = {
        _, _, _ in nil
      }
    public var markExported: @Sendable (_ nonce: String) async -> Bool = { _ in true }
    public var findPendingConnection:
      @Sendable (_ nonce: String) async throws -> PendingConnection? = { _ in nil }
    public var deletePendingConnection:
      @Sendable (_ nonce: String) async -> Result<Void, any Error> = { _ in .success(()) }
    public var pendingInviteDids: @Sendable () async throws -> [String] = { [] }
    public var waitingInviteDids: @Sendable () async throws -> [String] = { [] }
    public var expiredInviteDids: @Sendable () async throws -> [String] = { [] }
    public var parkMerge:
      @Sendable (_ ourDid: String, _ peerDid: String, _ oldChatId: String) async -> Bool =
        { _, _, _ in false }
    public var sweepExpiredInvites: @Sendable () async throws -> Void = {}
    public var dropUnansweredInvites:
      @Sendable (_ since: Int64, _ receivedOn: (String) -> Bool) async throws -> [String] = {
        _, _ in []
      }
    /// Unstubbed, the invitation is kept in `pendingInvitations` unless one with its invite id and
    /// sender is there already.
    public var storePendingInvitation: (@Sendable (ConnectionInvitation) async throws -> Bool)? =
      nil
    public var createInviteCode: @Sendable () async -> AppResult<InviteCode> = {
      .error(AppError.generalError(message: "createInviteCode is not stubbed"))
    }
    public var revokeShownInviteCode: @Sendable () async -> Bool = { true }
    /// Whether the sender is the requester the code answers; true until a test sets another.
    public var recordCodeRequest: @Sendable (_ senderDid: String) async -> Bool = { _ in true }
    public var takeInviteCode:
      @Sendable (_ code: Data, _ via: String, _ claim: Data) async -> CodeTake =
        { _, _, _ in .invalid }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())
  private let waiting = StateValue<[ConnectionInvitation]>([])
  private let readers = OSAllocatedUnfairLock<
    (next: Int, all: [Int: AsyncStream<Void>.Continuation])
  >(
    initialState: (0, [:]))

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  /// How many streams of `unconfirmedAccepts` are registered and not ended.
  public var unconfirmedReaderCount: Int { readers.withLock { $0.all.count } }

  /// One accept that ended unfinished, for every registered stream of `unconfirmedAccepts`.
  public func emitUnconfirmed() {
    let continuations = readers.withLock { Array($0.all.values) }
    for continuation in continuations { continuation.yield() }
  }

  public func generateInviteLink(contactName: String) async -> AppResult<String> {
    await state.record(.generateInviteLink(contactName: contactName), \.generateInviteLink)(
      contactName)
  }

  public func acceptInvitation(_ request: AcceptInvitationRequest) async throws
    -> AcceptInvitationResult
  {
    try await state.record(.acceptInvitation(request), \.acceptInvitation)(request)
  }

  public func resumeUnconfirmedAccepts(
    from mailboxDid: String?,
    onCommitted: @escaping @Sendable (_ conversationId: String) -> Void
  ) async throws -> Int {
    try await state.record(.resumeUnconfirmedAccepts, \.resumeUnconfirmedAccepts)(onCommitted)
  }

  public var unconfirmedAccepts: AsyncStream<Void> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let id = readers.withLock { readers in
      defer { readers.next += 1 }
      readers.all[readers.next] = continuation
      return readers.next
    }
    continuation.onTermination = { [weak self] _ in
      _ = self?.readers.withLock { $0.all.removeValue(forKey: id) }
    }
    return stream
  }

  public func sendAuthMessage(myDid: String, contactDid: String) async -> Result<String, any Error>
  {
    await state.record(.sendAuthMessage(myDid: myDid, contactDid: contactDid), \.sendAuthMessage)(
      myDid, contactDid)
  }

  public func sendInviteMessage(
    myDid: String, contactDid: String, nonce: String, contactName: String, keys: InviteKeys,
    kem: Data?, note: String?
  ) async -> Result<String, any Error> {
    await state.record(
      .sendInviteMessage(
        myDid: myDid, contactDid: contactDid, nonce: nonce, contactName: contactName,
        keys: keys, kem: kem, note: note),
      \.sendInviteMessage)(myDid, contactDid, nonce, contactName, keys)
  }

  public func fetchKnownTags(codeDid: String, nonce: String, via: String) async -> KnownTags? {
    await state.record(
      .fetchKnownTags(codeDid: codeDid, nonce: nonce, via: via), \.fetchKnownTags)(
        codeDid, nonce, via)
  }

  public func markExported(nonce: String) async -> Bool {
    await state.record(.markExported(nonce: nonce), \.markExported)(nonce)
  }

  public func findPendingConnection(nonce: String) async throws -> PendingConnection? {
    try await state.record(.findPendingConnection(nonce: nonce), \.findPendingConnection)(nonce)
  }

  public func deletePendingConnection(nonce: String) async -> Result<Void, any Error> {
    await state.record(.deletePendingConnection(nonce: nonce), \.deletePendingConnection)(nonce)
  }

  public func pendingInviteDids() async throws -> [String] {
    try await state.record(.pendingInviteDids, \.pendingInviteDids)()
  }

  public func waitingInviteDids() async throws -> [String] {
    try await state.read(\.waitingInviteDids)()
  }

  public func expiredInviteDidsOrThrow() async throws -> [String] {
    try await state.read(\.expiredInviteDids)()
  }

  public func parkMerge(ourDid: String, peerDid: String, oldChatId: String) async -> Bool {
    await state.record(
      .parkMerge(ourDid: ourDid, peerDid: peerDid, oldChatId: oldChatId), \.parkMerge)(
        ourDid, peerDid, oldChatId)
  }

  public func dropUnansweredInvites(since: Int64, receivedOn: @Sendable (String) -> Bool)
    async throws -> [String]
  {
    try await state.record(.dropUnansweredInvites(since: since), \.dropUnansweredInvites)(
      since, receivedOn)
  }

  public func sweepExpiredInvites() async throws {
    try await state.record(.sweepExpiredInvites, \.sweepExpiredInvites)()
  }

  /// The invitations stored and not removed, oldest first.
  public var pendingInvitations: [ConnectionInvitation] {
    get { waiting.value }
    set { waiting.value = newValue }
  }

  public func storePendingInvitation(_ invitation: ConnectionInvitation) async throws -> Bool {
    if let stub = state.record(.storePendingInvitation(invitation), \.storePendingInvitation) {
      return try await stub(invitation)
    }
    var stored = waiting.value
    if stored.contains(where: {
      $0.inviteId == invitation.inviteId && $0.senderDid == invitation.senderDid
    }) {
      return false
    }
    stored.append(invitation)
    waiting.value = stored
    return true
  }

  public func observePendingInvitations() -> AsyncThrowingStream<[ConnectionInvitation], any Error>
  {
    _ = state.record(.observePendingInvitations, \.storePendingInvitation)
    let source = waiting.observe()
    return AsyncThrowingStream { continuation in
      let reading = Task {
        for await rows in source { continuation.yield(rows) }
        continuation.finish()
      }
      continuation.onTermination = { _ in reading.cancel() }
    }
  }

  public func createInviteCode() async -> AppResult<InviteCode> {
    await state.record(.createInviteCode, \.createInviteCode)()
  }

  public func revokeShownInviteCode() async -> Bool {
    await state.record(.revokeShownInviteCode, \.revokeShownInviteCode)()
  }

  public func recordCodeRequest(nonce: String, senderDid: String, note: String?) async throws
    -> Bool
  {
    await state.record(
      .recordCodeRequest(nonce: nonce, senderDid: senderDid, note: note), \.recordCodeRequest)(
        senderDid)
  }

  public func declineCodeRequest(nonce: String) async throws {
    _ = state.record(.declineCodeRequest(nonce: nonce), \.storePendingInvitation)
  }

  public func takeInviteCode(_ code: Data, via: String, claim: Data) async -> CodeTake {
    await state.record(.takeInviteCode(via: via, claim: claim), \.takeInviteCode)(code, via, claim)
  }

  public func withdrawInviteDid(_ did: String) async {
    _ = state.record(.withdrawInviteDid(did), \.storePendingInvitation)
  }

  public func removePendingInvitation(inviteId: String, senderDid: String) async throws {
    _ = state.record(
      .removePendingInvitation(inviteId: inviteId, senderDid: senderDid), \.storePendingInvitation)
    waiting.value = waiting.value.filter {
      !($0.inviteId == inviteId && $0.senderDid == senderDid)
    }
  }
}

// MARK: - QrCodeRenderer

/// A `QrCodeRenderer` that renders `image` unless stubbed otherwise, recording each call.
public final class FakeQrCodeRenderer: QrCodeRenderer {
  public struct Call: Hashable, Sendable {
    public let content: String
    public let sizePixels: Int

    public init(content: String, sizePixels: Int) {
      self.content = content
      self.sizePixels = sizePixels
    }
  }

  public struct Stubs: Sendable {
    public var render: @Sendable (_ content: String, _ sizePixels: Int) throws -> CGImage = {
      _, _ in FakeQrCodeRenderer.image
    }

    public init() {}
  }

  /// The image an unstubbed render returns: one white pixel.
  public static let image: CGImage = {
    let context = CGContext(
      data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    context?.setFillColor(gray: 1, alpha: 1)
    context?.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    guard let image = context?.makeImage() else { fatalError("Could not draw the test image") }
    return image
  }()

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func render(content: String, sizePixels: Int) throws -> CGImage {
    try state.record(Call(content: content, sizePixels: sizePixels), \.render)(content, sizePixels)
  }
}

// MARK: - InvitationPrompter

/// An `InvitationPrompter` that records every call, standing in for the UI's prompt.
public final class RecordingInvitationPrompter: InvitationPrompter {
  /// A contact whose chat a probe found: the chat and the name.
  private let state = OSAllocatedUnfairLock(
    initialState: 0)

  public init() {}

  /// How many times a connection was announced as active.
  public var announcements: Int { state.withLock { $0 } }

  public func announceConnectionActive() {
    state.withLock { $0 += 1 }
  }
}

// MARK: - QrScanRepository

/// An in-memory `QrScanRepository`: a camera that is there and allowed, a scan stream that says
/// it has started and stays open, and every code valid, unless stubbed otherwise.
public final class FakeQrScanRepository: QrScanRepository {
  public enum Call: Hashable, Sendable {
    case getCameraPermissionState
    case requestCameraPermission
    case startScanning
    case stopScanning
    case validateConnectionCode(String)
    case hasCameraHardware
  }

  public struct Stubs: Sendable {
    public var getCameraPermissionState: @Sendable () async throws -> CameraPermissionState = {
      .granted
    }
    public var requestCameraPermission: @Sendable () async throws -> CameraPermissionState = {
      .granted
    }
    public var startScanning: @Sendable () -> AsyncStream<AppResult<QrScanResult>> = {
      AsyncStream { $0.yield(.loading) }
    }
    public var stopScanning: @Sendable () async throws -> Void = {}
    public var validateConnectionCode: @Sendable (_ code: String) async -> AppResult<Bool> = { _ in
      .success(true)
    }
    public var hasCameraHardware: @Sendable () async throws -> Bool = { true }

    public init() {}
  }

  private let state = FakeState<Call, Stubs>(Stubs())

  public init() {}

  public var calls: [Call] { state.calls }

  public func stub(_ update: (inout Stubs) -> Void) { state.stub(update) }

  public func getCameraPermissionState() async throws -> CameraPermissionState {
    try await state.record(.getCameraPermissionState, \.getCameraPermissionState)()
  }

  public func requestCameraPermission() async throws -> CameraPermissionState {
    try await state.record(.requestCameraPermission, \.requestCameraPermission)()
  }

  public func startScanning() -> AsyncStream<AppResult<QrScanResult>> {
    state.record(.startScanning, \.startScanning)()
  }

  public func stopScanning() async throws {
    try await state.record(.stopScanning, \.stopScanning)()
  }

  public func validateConnectionCode(_ code: String) async -> AppResult<Bool> {
    await state.record(.validateConnectionCode(code), \.validateConnectionCode)(code)
  }

  public func hasCameraHardware() async throws -> Bool {
    try await state.record(.hasCameraHardware, \.hasCameraHardware)()
  }
}

// MARK: - MediatorEndpointRepository

/// An in-memory `MediatorEndpointRepository` that serves the endpoint it is given, nil for a
/// build with no mediator URL; a test changes it through `endpoint`.
public final class FakeMediatorEndpointRepository: MediatorEndpointRepository {
  private let current: OSAllocatedUnfairLock<String?>

  public init(endpoint: String? = nil) {
    current = OSAllocatedUnfairLock(initialState: endpoint)
  }

  /// The endpoint served from now on.
  public var endpoint: String? {
    get { current.withLock { $0 } }
    set { current.withLock { $0 = newValue } }
  }

  public func getServiceEndpoint() -> String? { endpoint }
}

// MARK: - PendingInviteStore

extension PendingInviteStore {
  /// The code that waits in the store now, or nil: the first value of `awaiting`, which a reader
  /// gets as it starts.
  public var waiting: String? {
    get async {
      for await code in awaiting { return code }
      return nil
    }
  }
}
