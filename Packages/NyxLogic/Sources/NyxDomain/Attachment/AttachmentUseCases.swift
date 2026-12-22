import AVFoundation
import NyxFoundation
import NyxProtocol

// MARK: - Transfers

/// Stops the download of a received item, from the control on the progress ring of its bubble
/// (`docs/protocols/attachments.md`, "On the device"): nyx-android's
/// `CancelAttachmentDownloadUseCase`. The transfer layer ends the download, keeps what landed for a
/// later tap, and leaves the item `REMOTE` again, out of the automatic downloads' hands.
public struct CancelAttachmentDownloadUseCase: UseCase {
  private let transfers: any AttachmentTransferRepository

  public init(transfers: any AttachmentTransferRepository) {
    self.transfers = transfers
  }

  /// - Parameter params: the local id of the item, never its blob id.
  /// - Returns: whether a download was stopped; false, with nothing changed, when the item was not
  ///   downloading or the id is blank.
  public func callAsFunction(_ params: String) async throws -> Bool {
    if params.isBlank { return false }
    return try await transfers.stopDownload(attachmentId: params)
  }
}

/// Cancels an attachment message this device is still sending, or one that failed to send, from
/// the "Cancel" affordance under its bubble (`docs/protocols/attachments.md`, "On the device"):
/// nyx-android's `CancelAttachmentSendUseCase`. The blobs it uploaded are deleted on the mediator,
/// then its rows and files, so the bubble disappears.
///
/// A message whose descriptor already left cannot be cancelled: it is `SENT` or beyond, and the
/// transfer layer returns false with nothing changed.
public struct CancelAttachmentSendUseCase: UseCase {
  private let transfers: any AttachmentTransferRepository

  public init(transfers: any AttachmentTransferRepository) {
    self.transfers = transfers
  }

  /// - Parameter params: the message id.
  /// - Returns: whether the message was cancelled; false, with nothing changed, when it is gone,
  ///   was already sent, or the id is blank.
  public func callAsFunction(_ params: String) async throws -> Bool {
    if params.isBlank { return false }
    return try await transfers.cancel(messageId: params)
  }
}

/// Follows why each attachment message of this process failed for good, by message id
/// (`docs/protocols/attachments.md`, "On the device"), so a chat can put the reason under the
/// bubble beside Retry: nyx-android's `ObserveAttachmentSendFailuresUseCase`. Every chat sees the
/// same map; a message's reason goes when it is sent again or cancelled.
public struct ObserveAttachmentSendFailuresUseCase: NoParamsSyncUseCase {
  private let transfers: any AttachmentTransferRepository

  public init(transfers: any AttachmentTransferRepository) {
    self.transfers = transfers
  }

  /// `AttachmentTransferRepository.sendFailures`, which starts with the map as it stands.
  public func callAsFunction() -> AsyncStream<[String: AttachmentSendFailure]> {
    transfers.sendFailures
  }
}

// MARK: - Support

/// Follows what a whistle thread's organisation takes from the source, its `whistle_features`
/// record (`docs/protocols/attachments.md`), so the composer's attach control and mic follow
/// a later `features` without the chat being reopened: nyx-android's
/// `ObserveWhistleAttachmentSupportUseCase`.
public struct ObserveWhistleAttachmentSupportUseCase: Sendable {
  private let whistleAttachments: any WhistleAttachmentsRepository

  public init(whistleAttachments: any WhistleAttachmentsRepository) {
    self.whistleAttachments = whistleAttachments
  }

  /// `conversationId`'s record, now and on every change.
  public func callAsFunction(conversationId: String) -> AsyncThrowingStream<
    PeerAttachmentSupport, any Error
  > {
    whistleAttachments.observeSupport(conversationId: conversationId)
  }
}

/// Whether this device has sent an image in a whistle thread yet, in any state: the photo warning
/// of the attachments protocol comes before the first one only.
public struct HasSentWhistleImageUseCase: Sendable {
  private let whistleAttachments: any WhistleAttachmentsRepository

  public init(whistleAttachments: any WhistleAttachmentsRepository) {
    self.whistleAttachments = whistleAttachments
  }

  public func callAsFunction(conversationId: String) async throws -> Bool {
    try await whistleAttachments.hasSentImage(conversationId: conversationId)
  }
}

// MARK: - Export

/// Takes a received item out of the app at the user's tap (`docs/protocols/attachments.md`, "On the
/// device"): nyx-android's `ExportAttachmentUseCase`.
///
/// - `ExportAttachmentRequest.options`: what the item offers, the confirmation an "Open with" or
///   a "Share" of it asks for first, and the document a save of it creates, named and typed by
///   what its bytes are. Direct and group conversations only; nothing in a whistle thread, and
///   nothing for an item that is not on this device.
/// - `ExportAttachmentRequest.deliver`: "Open with" or "Share", once the user confirmed. The item
///   is decrypted into a copy that the one app the UI starts can read; the copy goes when that app
///   returns (`ExportAttachmentRequest.finished`), after 10 minutes at the latest, and at the app
///   lock.
/// - `ExportAttachmentRequest.save`: "Save to device" into the document the user picked from the
///   options' `SaveDocument`, with no copy anywhere else.
///
/// Each action is checked again against what the item offers, whatever the UI showed, so a
/// hand-off asked for `ExportAction.save` is refused here and a save of an item that offers none
/// there.
public struct ExportAttachmentUseCase: UseCase {
  private let exports: any AttachmentExportRepository

  public init(exports: any AttachmentExportRepository) {
    self.exports = exports
  }

  public func callAsFunction(_ params: ExportAttachmentRequest) async throws
    -> ExportAttachmentResult
  {
    switch params {
    case .options(let attachmentId):
      return .offered(options: try await exports.options(attachmentId: attachmentId))
    case .deliver(let attachmentId, let action):
      switch action {
      case .save:
        return .refused(reason: .notOffered)
      case .openWith, .share:
        return try await exports.deliver(attachmentId: attachmentId, action: action)
      }
    case .save(let attachmentId, let documentUri):
      return try await exports.save(attachmentId: attachmentId, documentUri: documentUri)
    case .finished(let ticket):
      try await exports.finished(ticket: ticket)
      return .finished
    }
  }
}

// MARK: - Playback

/// The parameters of `OpenAttachmentPlayerUseCase`.
public struct OpenAttachmentPlayerParams: Sendable, Hashable {
  /// The local id of the video or voice note, never its blob id.
  public var attachmentId: String
  /// `AttachmentKind.video` or `AttachmentKind.voice`; it chooses the audio session settings.
  public var kind: AttachmentKind

  public init(attachmentId: String, kind: AttachmentKind) {
    self.attachmentId = attachmentId
    self.kind = kind
  }
}

/// Opens the player of a video or a voice note the user wants to hear or watch
/// (`docs/protocols/attachments.md`, "On the device"): nyx-android's `OpenAttachmentPlayerUseCase`.
/// The player comes back with nothing playing: the screen plays it and closes it through
/// `CloseAttachmentPlayerUseCase` when it leaves. Main actor only.
@MainActor
public struct OpenAttachmentPlayerUseCase {
  private let playback: any AttachmentPlaybackRepository

  public init(playback: any AttachmentPlaybackRepository) {
    self.playback = playback
  }

  /// - Throws: when the kind is neither a video nor a voice note.
  public func callAsFunction(_ params: OpenAttachmentPlayerParams) throws -> AVPlayer {
    try playback.openPlayer(attachmentId: params.attachmentId, kind: params.kind)
  }
}

/// Closes a player `OpenAttachmentPlayerUseCase` opened, once its screen is done with it
/// (`docs/protocols/attachments.md`, "On the device"): nyx-android's
/// `CloseAttachmentPlayerUseCase`. The player is released and forgotten. One the app lock already
/// released is left alone. Main actor only.
@MainActor
public struct CloseAttachmentPlayerUseCase {
  private let playback: any AttachmentPlaybackRepository

  public init(playback: any AttachmentPlaybackRepository) {
    self.playback = playback
  }

  public func callAsFunction(_ params: AVPlayer) {
    playback.closePlayer(params)
  }
}

// MARK: - Voice notes

/// Follows the voice-note recording: idle, recording with the time so far, or ended by itself
/// (`docs/protocols/attachments.md`, "On the device").
public struct ObserveVoiceRecordingUseCase: NoParamsSyncUseCase {
  private let recordings: any VoiceRecordingRepository

  public init(recordings: any VoiceRecordingRepository) {
    self.recordings = recordings
  }

  public func callAsFunction() -> AsyncStream<VoiceRecordingState> {
    recordings.state
  }
}

/// The pause or the resume of a locked recording: the same note goes on, and the time paused is
/// not in it.
public struct SetVoiceRecordingPausedUseCase: UseCase {
  private let recordings: any VoiceRecordingRepository

  public init(recordings: any VoiceRecordingRepository) {
    self.recordings = recordings
  }

  public func callAsFunction(_ paused: Bool) async throws {
    try await recordings.setPaused(paused)
  }
}

/// The mic was pressed: the recording starts, if the microphone opens and none is running.
public struct StartVoiceRecordingUseCase: NoParamsUseCase {
  private let recordings: any VoiceRecordingRepository

  public init(recordings: any VoiceRecordingRepository) {
    self.recordings = recordings
  }

  public func callAsFunction() async throws -> VoiceRecordingStart {
    try await recordings.start()
  }
}

/// The mic was let go, or the recording has to stop (the screen left the foreground, the note
/// reached its limit): the note becomes a draft the composer holds, or nothing when it was too
/// short or could not be prepared.
public struct StopVoiceRecordingUseCase: NoParamsUseCase {
  private let recordings: any VoiceRecordingRepository

  public init(recordings: any VoiceRecordingRepository) {
    self.recordings = recordings
  }

  public func callAsFunction() async throws -> VoiceRecordingResult {
    try await recordings.stop()
  }
}

/// The recording was slid away, or its screen is gone: it ends and nothing is kept. nyx-android's
/// `DiscardVoiceRecordingUseCase`.
public struct DiscardVoiceRecordingUseCase: NoParamsSyncUseCase {
  private let recordings: any VoiceRecordingRepository

  public init(recordings: any VoiceRecordingRepository) {
    self.recordings = recordings
  }

  public func callAsFunction() {
    recordings.discard()
  }
}

/// Reads the speed the user left voice notes at, or nil if they never changed it
/// (`docs/protocols/attachments.md`, "On the device").
public struct GetPlaybackSpeedUseCase: NoParamsSyncUseCase {
  private let repository: any PlaybackSpeedRepository

  public init(repository: any PlaybackSpeedRepository) {
    self.repository = repository
  }

  public func callAsFunction() throws -> Float? {
    try repository.speed()
  }
}

/// Remembers the speed the user chose for voice notes (`docs/protocols/attachments.md`, "On the
/// device"). nyx-android's `SetPlaybackSpeedUseCase`.
public struct SetPlaybackSpeedUseCase: SyncUseCase {
  private let repository: any PlaybackSpeedRepository

  public init(repository: any PlaybackSpeedRepository) {
    self.repository = repository
  }

  public func callAsFunction(_ speed: Float) throws {
    try repository.setSpeed(speed)
  }
}

// MARK: - Media screen

/// The three tabs of a conversation's media screen: Media (pictures and videos), Links and Files,
/// each a window of the newest rows (nyx-android's `ObserveConversationMediaUseCase`).
///
/// A message with a time (a disappearing message) leaves the lists when its time runs out, while
/// the screen is open: the window is read again at the earliest `expiresAt` in it, whether or not
/// the sweep has deleted the row by then. The wait is made of slices of at most 30 s
/// against the wall clock, so a phone that slept through the time catches up within a slice of
/// waking.
///
/// A larger `limit` is a new stream: the caller stops iterating the old one. Nothing here reaches
/// the network: the rows come from the database, and a link is only text.
public struct ObserveConversationMediaUseCase: Sendable {
  private let repository: any ConversationMediaRepository
  private let clock: any NyxClock
  private let sleeper: any Clock<Duration>

  public init(repository: any ConversationMediaRepository, clock: any NyxClock = SystemClock()) {
    self.init(repository: repository, clock: clock, sleeper: ContinuousClock())
  }

  init(
    repository: any ConversationMediaRepository, clock: any NyxClock, sleeper: any Clock<Duration>
  ) {
    self.repository = repository
    self.clock = clock
    self.sleeper = sleeper
  }

  /// The pictures and videos of `conversationId`, newest first, `limit` of them.
  public func media(conversationId: String, limit: Int) -> AsyncThrowingStream<
    ConversationMediaPage<ConversationMediaItem>, any Error
  > {
    windowed(
      expiresAt: { $0.expiresAt },
      read: { now in
        repository.observeMedia(conversationId: conversationId, now: now, limit: limit)
      })
  }

  /// The files of `conversationId`, newest first, `limit` of them.
  public func files(conversationId: String, limit: Int) -> AsyncThrowingStream<
    ConversationMediaPage<ConversationMediaItem>, any Error
  > {
    windowed(
      expiresAt: { $0.expiresAt },
      read: { now in
        repository.observeFiles(conversationId: conversationId, now: now, limit: limit)
      })
  }

  /// The newest `limit` messages of `conversationId` whose text may hold a link.
  public func linkMessages(conversationId: String, limit: Int) -> AsyncThrowingStream<
    ConversationMediaPage<LinkMessage>, any Error
  > {
    windowed(
      expiresAt: { $0.expiresAt },
      read: { now in
        repository.observeLinkMessages(conversationId: conversationId, now: now, limit: limit)
      })
  }

  /// What a read of the window, or the wait for its earliest time, reports.
  private enum Event<Row: Sendable & Hashable>: Sendable {
    case page(ConversationMediaPage<Row>, read: Int)
    case failed(any Error, read: Int)
    case ended(read: Int)
    case due(read: Int)
  }

  /// `read` at the wall clock, read again once the earliest time `expiresAt` names in the page last
  /// read has come. A page of the read before is never passed on after the next read began.
  private func windowed<Row: Sendable & Hashable>(
    expiresAt: @escaping @Sendable (Row) -> Int64?,
    read:
      @escaping @Sendable (_ now: Int64) -> AsyncThrowingStream<
        ConversationMediaPage<Row>, any Error
      >
  ) -> AsyncThrowingStream<ConversationMediaPage<Row>, any Error> {
    AsyncThrowingStream { continuation in
      let (events, sink) = AsyncStream<Event<Row>>.makeStream()
      let task = Task {
        var generation = 0
        var reading: Task<Void, Never>?
        var wake: Task<Void, Never>?
        defer {
          reading?.cancel()
          wake?.cancel()
        }
        func startRead() {
          generation += 1
          let current = generation
          let stream = read(clock.currentTimeMillis)
          reading = Task {
            do {
              for try await page in stream { sink.yield(.page(page, read: current)) }
              sink.yield(.ended(read: current))
            } catch {
              sink.yield(.failed(error, read: current))
            }
          }
        }
        startRead()
        for await event in events {
          switch event {
          case .page(let page, let read) where read == generation:
            continuation.yield(page)
            wake?.cancel()
            let current = generation
            wake = page.items.compactMap(expiresAt).min().map { next in
              Task {
                try? await clock.wait(until: next, sleeper: sleeper)
                if !Task.isCancelled { sink.yield(.due(read: current)) }
              }
            }
          case .failed(let error, let read) where read == generation:
            continuation.finish(throwing: error)
            return
          case .ended(let read) where read == generation:
            continuation.finish()
            return
          case .due(let read) where read == generation:
            reading?.cancel()
            startRead()
          default:
            continue
          }
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}
