import CoreGraphics
import Foundation
import NyxAttachments
import NyxBlobCrypto
import NyxData
import NyxDesignSystem
import NyxDomain
import NyxNavia
import NyxNetwork
import NyxProtocol
import NyxShareCore
import os

/// The design system's picture loader over the organisation logo fetcher: every avatar and logo
/// goes through the mediator-only fetch, which refuses any other host. What it fetched stays in
/// the fetcher's memory cache.
struct OrgLogoImageLoader: RemoteImageLoading {
  let fetcher: OrgLogoFetcher

  func image(at url: URL, maxPixelSize: CGFloat) async -> CGImage? {
    await fetcher.logo(at: url, maxPixelSize: Self.pixels(maxPixelSize))
  }

  func cachedImage(at url: URL, maxPixelSize: CGFloat) -> CGImage? {
    fetcher.cachedLogo(at: url, maxPixelSize: Self.pixels(maxPixelSize))
  }

  private static func pixels(_ maxPixelSize: CGFloat) -> Int { Int(maxPixelSize.rounded(.up)) }
}

/// The in-memory image caches the app lock empties as one: the attachments' decoded images and
/// the organisation logos.
struct ImageCachesCleanup: AttachmentImageCacheCleanup {
  let caches: [any AttachmentImageCacheCleanup]

  @MainActor func clear() {
    for cache in caches { cache.clear() }
  }
}

/// The inbound journal of the session, for the socket manager, which the app builds before any
/// PIN: each call resolves the session's recorder, so building the manager and dialling read no
/// database, as Android's `dagger.Lazy<InboxJournalDao>`. Before the PIN a call throws the key
/// gate's refusal.
struct SessionInboxJournal: InboxJournaling {
  let recorder: @Sendable () throws -> InboxJournalRecorder

  func admit(_ candidate: InboxRow) async throws -> InboxAdmission {
    try await recorder().admit(candidate)
  }

  func claim(_ digest: String) async throws -> InboxRow? {
    try await recorder().claim(digest)
  }

  func pending() async throws -> [InboxRow] {
    try await recorder().pending()
  }

  func markDone(_ digest: String) async throws -> Int {
    try await recorder().markDone(digest)
  }

  func recordFailure(_ digest: String) async throws -> InboxRow? {
    try await recorder().recordFailure(digest)
  }

  func releaseAttempt(_ digest: String) async throws -> Int {
    try await recorder().releaseAttempt(digest)
  }

  func pruneSettled(before cutoffMillis: Int64) async throws -> Int {
    try await recorder().pruneSettled(before: cutoffMillis)
  }
}

/// The ratchet of the session, for the socket manager, which the app builds before any PIN: each
/// call resolves the session's service, so building the manager and dialling read no database.
struct SessionRatchetReceiving: RatchetReceiving {
  let service: @Sendable () -> RatchetService

  func receive(
    _ frame: RatchetFrame, candidate: InboxRow, document: @Sendable (RatchetWire.Inner) -> String
  ) async throws -> RatchetReceiveOutcome {
    try await service().receive(frame, candidate: candidate, document: document)
  }

  func admits(_ frame: RatchetFrame) async throws -> Bool {
    try await service().admits(frame)
  }

  func rootOf(_ did: String) async throws -> String {
    try await service().rootOf(did)
  }
}

/// Lets go of the pickle key of the Olm sessions at the lock: the next unlock derives it again
/// from the database passphrase.
struct RatchetLockCleanup: AppLockCleanup {
  let provider: SessionRatchetCryptoProvider

  @MainActor func onLocked() throws {
    provider.release()
  }
}

/// The advertise attributes of the session's stores, for the advertiser, which the app builds
/// before any PIN: each call resolves the session's reader, as Android's
/// `dagger.Lazy<ReceiveDidAttributesReader>`.
struct SessionReceiveDidAttributes: ReceiveDidAttributesReading {
  let reader: @Sendable () throws -> ReceiveDidAttributesReader

  func attributesFor(_ did: String, request: AdvertiseRequest) async throws -> AdvertiseAttrs? {
    try await reader().attributesFor(did, request: request)
  }
}

/// The invitation prompter the incoming invitation handler is built with: the app-wide modal host,
/// which lives on the main actor and is made after the container. Android hands the handler the
/// singleton `GlobalModalManager` itself; here the container hands it this relay, and the shell
/// connects the host once it is made. A confirmation before then has no host to show it and is
/// dropped, which cannot happen in the app: the host is made before the socket can connect.
final class InvitationPrompterRelay: InvitationPrompter {
  private let target = OSAllocatedUnfairLock<(any InvitationPrompter)?>(initialState: nil)

  func connect(_ prompter: any InvitationPrompter) {
    target.withLock { $0 = prompter }
  }

  func announceConnectionActive() {
    target.withLock { $0 }?.announceConnectionActive()
  }
}

/// Tells the person once per process that a page of their chats was found damaged in a session
/// that is open. The query that met it failed and the rest goes on, so the notice is all there is
/// to say; the shell connects the modal host that shows it.
final class ChatsDamagedNotice: Sendable {
  private let state = OSAllocatedUnfairLock<(told: Bool, show: (@Sendable @MainActor () -> Void)?)>(
    initialState: (false, nil))

  func connect(_ show: @escaping @Sendable @MainActor () -> Void) {
    state.withLock { $0.show = show }
  }

  /// Called from any thread each time a query meets damage; only the first call of the process
  /// shows anything.
  func raise() {
    let show = state.withLock { state -> (@Sendable @MainActor () -> Void)? in
      guard !state.told, let show = state.show else { return nil }
      state.told = true
      return show
    }
    if let show { Task { @MainActor in show() } }
  }
}

/// The socket's connector for a build that names no mediator (`MediatorEndpoint.fromBundle`
/// returned nil): every dial fails at once and reaches no network, so the socket backs off and
/// tries again as it does for a mediator that cannot be reached.
struct UnconfiguredMediatorConnecting: WebSocketConnecting {
  /// The endpoint the socket manager is built with in such a build. Nothing dials it.
  static let endpoint: MediatorEndpoint = {
    guard
      let endpoint = MediatorEndpoint(
        webSocketURL: "wss://mediator.invalid", mediatorDID: "did:peer:unconfigured")
    else { preconditionFailure("The placeholder endpoint is a valid one") }
    return endpoint
  }()

  func connect(to url: URL) -> any WebSocketTransport {
    FailedWebSocketTransport(reason: "No mediator endpoint")
  }
}

/// The attach sheet's length check of a picked video (`VideoLengthProbe`): the transcoder's own
/// probe, which decodes no frame, refusing it as too long. A video it cannot read is not refused
/// here, and the preparer probes it again and refuses it there. nyx-android's inspector calls
/// `VideoTranscoder.probe` the same way.
struct TranscoderVideoLength: VideoLengthProbe {
  let transcoder: any VideoTranscoder

  func isTooLong(_ source: String) async -> Bool {
    await transcoder.probe(source) == .refused(.tooLong)
  }
}

/// The attachment transfers as the session manager stops them at a logout: `transfers`, whose
/// `stopAtLogout()` stops every transfer and empties `tmp/` and the export directory, after which
/// the share that waits for a conversation, what the share extension staged and the copies of the
/// attach sheet's picks go too (`PickedFiles.empty()`), as `tmp/` does. Every other call is
/// forwarded unchanged.
struct LogoutEmptyingTransfers: AttachmentTransferRepository {
  let transfers: any AttachmentTransferRepository
  let picks: PickedFiles
  let pendingShare: PendingShareStore
  let shareInbox: ShareInbox?

  var sendFailures: AsyncStream<[String: AttachmentSendFailure]> { transfers.sendFailures }

  func enqueueSend(messageId: String) async throws {
    try await transfers.enqueueSend(messageId: messageId)
  }

  func cancel(messageId: String) async throws -> Bool {
    try await transfers.cancel(messageId: messageId)
  }

  func replayOf(messageId: String) async throws -> OutboxReplay {
    try await transfers.replayOf(messageId: messageId)
  }

  func rescheduleAfterPin() async throws {
    try await transfers.rescheduleAfterPin()
  }

  /// Stops the transfers, then empties the picks' copies whether or not that threw.
  func stopAtLogout() async throws {
    defer {
      pendingShare.cancel()
      shareInbox?.discardAll()
      ShareHandoff().withdraw()
      picks.empty()
    }
    try await transfers.stopAtLogout()
  }

  func onDescriptorStored(messageId: String) {
    transfers.onDescriptorStored(messageId: messageId)
  }

  func download(attachmentId: String) async throws -> Bool {
    try await transfers.download(attachmentId: attachmentId)
  }

  func stopDownload(attachmentId: String) async throws -> Bool {
    try await transfers.stopDownload(attachmentId: attachmentId)
  }
}
