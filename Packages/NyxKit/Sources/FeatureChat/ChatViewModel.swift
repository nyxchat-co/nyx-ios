import AVFoundation
import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import Observation

/// The one-shot instructions of the chat screen, which the screen hands to the composition root:
/// where Android's view model calls its `NavigationHandler` itself.
public enum ChatEvent: Hashable, Sendable {
  /// Leave the chat: `navigationHandler.navigateUp()`.
  case navigateBack
  /// Open the live chat that took over this one in its place, with no line of its own
  /// (`navigate(chatRoute(id)) { launchSingleTop = true }`).
  case openTakenOverChat(conversationId: String)
  /// Open the member picker of the group: `navigate(Destinations.groupMembersRoute(groupId))`,
  /// single top.
  case openGroupMembers(groupId: String)
  /// Open the viewer on an image or a video of the conversation:
  /// `navigate(Destinations.attachmentViewerRoute(conversationId, attachmentId))`, single top.
  case openAttachmentViewer(conversationId: String, attachmentId: String)
  /// Open the conversation's media screen (media, links and files):
  /// `navigate(Destinations.conversationMediaRoute(conversationId))`, single top.
  case openConversationMedia(conversationId: String)
  /// Open the Tor settings, from the banner of a whistle that has waited long for Tor:
  /// `navigate(Destinations.torSettings)`, single top.
  case openTorSettings
  /// Open the paywall: a call or a notice of this chat needs a subscription.
  case openSubscription(PaywallReason)
}

/// What the chat's own guards fail with: Android's `IllegalStateException` and
/// `IllegalArgumentException`, by message. The messages name no identifier.
struct ChatStateError: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = description
  }
}

/// Drives one chat: nyx-android's `ui/chat/ChatViewModel.kt`. It loads the conversation and its
/// messages, sends texts, attachments and voice notes, marks the other side's messages read, and
/// runs the header's menu, the member sheet and the group and whistle actions.
///
/// Android loads in the view model's `init`. Here it loads when the screen first appears
/// (`onAppear()`) and building the view model does nothing: SwiftUI runs a screen's initializer on
/// every evaluation of its parent and keeps only the first `@State` value. What a handler changes
/// before its job's first suspension it changes inside the call, before the job is launched, as
/// Android's `Dispatchers.Main.immediate` runs a job up to there at once.
///
/// Android follows `uiState` for whether the chat is a whistle, and restarts the feature stream
/// with `flatMapLatest` when it changes; here the handlers that change what it reads restart it
/// (`followWhistleAttachmentSupport()`).
///
/// The voice note player (`AttachmentPlaybackController`) and the export menu of received items
/// (`AttachmentExportController`) are the design system's controllers, which the chat and the
/// attachment viewer share; their jobs are this view model's.
@MainActor
@Observable
public final class ChatViewModel: BaseViewModel {
  /// How long "Hold to record" stays under the composer after a tap on the mic:
  /// `VOICE_HOLD_HINT_MS`.
  static let voiceHoldHint = Duration.milliseconds(2_000)

  /// How many messages the chat holds at first, and how many each page of older ones adds:
  /// `WINDOW_PAGE`.
  static let windowPage = 200

  /// Messages kept newer than the one a jump lands on, so the target is not at the window's
  /// edge: `JUMP_CONTEXT`.
  static let jumpContext = 30

  /// The most rows a chat opened at its first unread message loads for it: past that the list
  /// opens at the latest, without the "new messages" line: `UNREAD_WINDOW_MAX`.
  static let unreadWindowMax = 3 * windowPage

  /// How long a jump waits for the window to reach its target before it gives up:
  /// `JUMP_TIMEOUT_MS`.
  static let jumpTimeout = Duration.seconds(5)

  /// How long a share into this chat waits for the conversation's gates to load:
  /// `SHARED_IN_READY_TIMEOUT_MS`.
  static let sharedInReadyTimeout = Duration.milliseconds(3_000)

  /// Rows of the conversation's text a search reads at a time: `SEARCH_PAGE`.
  nonisolated static let searchPage = 2_000

  /// How long typing must pause before the conversation is searched: `SEARCH_DEBOUNCE_MS`.
  static let searchDebounce = Duration.milliseconds(250)

  /// How long typing must pause before the first link of the draft is loaded for its preview:
  /// `LINK_PREVIEW_DEBOUNCE_MS`.
  static let linkPreviewDebounce = Duration.milliseconds(600)

  /// How long typing must pause before the draft is written to the conversation's row.
  static let draftDebounce = Duration.milliseconds(500)

  public internal(set) var state = ChatUiState() {
    didSet {
      if state.messageInput != oldValue.messageInput || state.replyingTo != oldValue.replyingTo
        || state.replyingToMessageId != oldValue.replyingToMessageId
      {
        draftChanged()
      }
    }
  }

  /// The reactions of this chat: held on its messages, set and taken back, and who made
  /// them. The screen draws them under the bubbles.
  public let reactions: MessageReactionsViewModel

  /// The pins of this chat: the ones that hold, the banner's place among them, and the choice
  /// that sets or takes one off.
  public let pins: MessagePinsViewModel

  /// The reminders on the notes of this chat, when it is the Note to self chat.
  public let reminders: NoteRemindersViewModel

  /// The conversation this chat shows: Android's `conversationId` navigation argument.
  public let conversationId: String

  let getChatMessagesUseCase: GetChatMessagesUseCase
  private let getConversationByIdUseCase:
    any UseCase<String, AsyncThrowingStream<Conversation?, any Error>>
  let sendMessageUseCase: any UseCase<SendMessageParams, Message>
  let buildLinkPreviewUseCase: any UseCase<BuildLinkPreviewUseCase.Params, LinkPreview?>
  private let getIncognitoKeyboardEnabledUseCase: any NoParamsSyncUseCase<Bool>
  let markMessagesAsReadUseCase: any UseCase<MarkMessagesAsReadParams, Void>
  let getGroupMembersUseCase: GetGroupMembersUseCase
  let getGroupSendersUseCase: GetGroupSendersUseCase
  let deleteConversationUseCase: DeleteConversationUseCase
  let setConversationMutedUseCase: SetConversationMutedUseCase
  let setConversationBlockedUseCase: SetConversationBlockedUseCase
  let setConversationDraftUseCase: SetConversationDraftUseCase
  let resendMessageUseCase: ResendMessageUseCase
  let closeWhistleUseCase: CloseWhistleUseCase
  let leaveGroupUseCase: LeaveGroupUseCase
  let removeGroupMemberUseCase: RemoveGroupMemberUseCase
  let renameGroupUseCase: RenameGroupUseCase
  let observeGroupAdminUseCase: ObserveGroupAdminUseCase
  let observeUpdateRequired: @Sendable () -> AsyncStream<UpdateRequired?>
  let observeWhistleBusy: @Sendable (String) -> AsyncStream<Int64?>
  let observeOwnPicture: @Sendable () -> AsyncThrowingStream<AttachmentImageRef?, any Error>
  let observeChatSetup: @Sendable (String) -> AsyncStream<ChatSetup?>
  /// The ask for a chat that is not set up on this linked device. Set by the composition root.
  @ObservationIgnored public var chatAsks: ObserveChatSetupUseCase?
  @ObservationIgnored var isChatSetupKnown = false
  /// Lets a share this chat cannot take wait for another one. Set by the composition root.
  @ObservationIgnored public var handBackShare: (@MainActor (SharedContent) -> Void)?
  let whistleTransport: any WhistleTransport
  let whistleVoiceWarning: (any WhistleVoiceWarningRepository)?
  let setGroupPictureUseCase: SetGroupPictureUseCase?
  let makeAvatar: AvatarMaking
  let getGroupsWeWereRemovedFromUseCase: GetGroupsWeWereRemovedFromUseCase
  let sendAttachmentsUseCase: any UseCase<SendAttachmentsParams, Message>
  let observeWhistleAttachmentSupportUseCase: ObserveWhistleAttachmentSupportUseCase
  let hasSentWhistleImageUseCase: HasSentWhistleImageUseCase
  let classifyPickedAttachmentsUseCase:
    any UseCase<ClassifyPickedAttachmentsParams, ClassifiedPicks>
  let keepCapturedPhotoUseCase: KeepCapturedPhotoUseCase
  let discardCapturedPhotoUseCase: DiscardCapturedPhotoUseCase
  let startCameraVideoUseCase: any NoParamsUseCase<CameraVideoTarget?>
  let keepCameraVideoUseCase: any UseCase<String, KeptCameraVideo?>
  let discardCameraVideoUseCase: DiscardCameraVideoUseCase
  let downloadAttachmentUseCase: any UseCase<DownloadAttachmentParams, Bool>
  let cancelAttachmentSendUseCase: any UseCase<String, Bool>
  let cancelAttachmentDownloadUseCase: any UseCase<String, Bool>
  let observeAttachmentSendFailuresUseCase:
    any NoParamsSyncUseCase<AsyncStream<[String: AttachmentSendFailure]>>
  let observeVoiceRecordingUseCase: any NoParamsSyncUseCase<AsyncStream<VoiceRecordingState>>
  let startVoiceRecordingUseCase: any NoParamsUseCase<VoiceRecordingStart>
  let stopVoiceRecordingUseCase: any NoParamsUseCase<VoiceRecordingResult>
  let discardVoiceRecordingUseCase: any NoParamsSyncUseCase<Void>
  let setVoiceRecordingPausedUseCase: any UseCase<Bool, Void>
  private let exportAttachmentUseCase: any UseCase<ExportAttachmentRequest, ExportAttachmentResult>
  private let openAttachmentPlayerUseCase: OpenAttachmentPlayerUseCase
  private let closeAttachmentPlayerUseCase: CloseAttachmentPlayerUseCase
  private let getPlaybackSpeedUseCase: any NoParamsSyncUseCase<Float?>
  let setPlaybackSpeedUseCase: any SyncUseCase<Float, Void>
  let setChatTimerUseCase: any UseCase<SetChatTimerParams, TimerChange>
  let editMessageUseCase: any UseCase<EditMessageParams, EditOutcome>
  let scheduleMessageUseCase: ScheduleMessageUseCase
  let rescheduleMessageUseCase: RescheduleMessageUseCase
  let editScheduledMessageUseCase: EditScheduledMessageUseCase
  let sendScheduledNowUseCase: SendScheduledNowUseCase
  let cancelScheduledMessageUseCase: CancelScheduledMessageUseCase
  private let makeMediaPlayer: @MainActor (AVPlayer) -> any AttachmentMediaPlayer
  let pickStaging: (any AttachmentPickStaging)?
  let photoEditor: (any PhotoEditorRepository)?
  let clock: any Clock<Duration>
  let eventSource = ViewModelEvents<ChatEvent>()
  let messageSource = ViewModelEvents<L10nKey>()

  /// The one voice note playing in this chat (`docs/protocols/attachments.md`, "On the device"), a
  /// sent one or the pending note of the composer. It publishes into `ChatUiState.voicePlayback`; a
  /// player that cannot be opened or that fails is reported once as "Couldn't be opened". The speed
  /// the user left notes at is read when the first one opens, and each speed chosen is stored.
  @ObservationIgnored lazy var voicePlayback = AttachmentPlaybackController(
    scope: self,
    openPlayer: { [openAttachmentPlayerUseCase, makeMediaPlayer] attachmentId, kind in
      makeMediaPlayer(
        try openAttachmentPlayerUseCase(
          OpenAttachmentPlayerParams(attachmentId: attachmentId, kind: kind)))
    },
    closePlayer: { [closeAttachmentPlayerUseCase] player in
      closeAttachmentPlayerUseCase(player.player)
    },
    onPlayback: { [weak self] playback in self?.state.voicePlayback = playback },
    onFailure: { [weak self] in self?.messageSource.send(.attachmentStateUnopenable) },
    clock: clock,
    storedSpeed: (try? getPlaybackSpeedUseCase()) ?? nil,
    onSpeedChosen: { [weak self] speed in self?.storeSpeed(speed) },
    onEnded: { [weak self] attachmentId in self?.playNextVoiceNote(after: attachmentId) })

  /// "Open with", "Share" and "Save to device" of this chat's received items
  /// (`docs/protocols/attachments.md`, "On the device"): the menu, the confirmation and what is out
  /// in another app. Its refusals and its "Saved" go out as `transientMessages`.
  @ObservationIgnored public private(set) lazy var attachmentExport = AttachmentExportController(
    scope: self,
    exportAttachment: exportAttachmentUseCase,
    onMessage: { [weak self] message in self?.messageSource.send(message) })

  /// The voice note the composer holds (`ChatUiState.pendingVoiceNote`), with its key; one at most.
  @ObservationIgnored var voiceDraft: (any VoiceNoteDraft)?

  /// The last of the mic's press, release and cancel jobs, which the next one waits for, so each
  /// acts on what the one before left.
  @ObservationIgnored var voiceTail: Task<Void, Never>?

  /// A press of this screen's mic has started a recording, or may still: the screen ends it when
  /// it goes.
  @ObservationIgnored var ownsVoiceRecording = false

  @ObservationIgnored var voiceHoldHintJob: Task<Void, Never>?

  /// `onCleared()` ran: whatever a recording still hands over is discarded.
  @ObservationIgnored var isCleared = false

  /// The time and loudness of the recording under way, for the composer's strip.
  let voiceMeter = VoiceMeter()

  /// The pending photo the editor is open on, with its bitmap, while it is; nil otherwise.
  var editing: PhotoEditing?
  /// Whether Done is writing the edited photo; the editor stays up until it has replaced the item.
  var isSavingEdit = false

  /// The shares into this chat that wait for its gates to load, by arrival, each with the job
  /// that gives up on it; `onCleared()` hands what they hold back.
  @ObservationIgnored var sharedInWaiting: [Int: SharedInWait] = [:]
  @ObservationIgnored var nextSharedIn = 0

  /// The picks each job of `addPicked(_:fromPhotoPicker:)` is reading, by job, none of them in the
  /// selection yet: `onCleared()` hands them back when the chat goes before a job ends, or before
  /// it runs at all.
  @ObservationIgnored var picksBeingRead: [Int: [String]] = [:]
  @ObservationIgnored var nextPickRead = 0

  /// The send the whistle warnings on screen are for; nil while none is up.
  @ObservationIgnored var whistleSend: AttachmentSend?

  /// Reading whether a photo went out already, before the first warning shows; nil once it ended.
  @ObservationIgnored var whistleSendJob: Task<Void, Never>?

  /// This screen is deleting its own conversation, which then ends the screen by itself.
  @ObservationIgnored var deleting = false

  /// The other side deleted the conversation while a screen covered the chat.
  @ObservationIgnored var goneWhileCovered = false

  /// The chat that took over a PENDING direct chat the other side's accept folded into it, found
  /// while a screen covered the chat.
  @ObservationIgnored var takenOverWhileCovered: String?

  /// The live direct chat with a peer, which the shell wires to `GetConversationForContactUseCase`.
  @ObservationIgnored public var findChatWith: @MainActor (String) async -> Conversation? = { _ in
    nil
  }

  /// Told the chat's name when a delete with the box "also delete for them" ticked has gone
  /// through: the shell says the other side was asked to erase its copy.
  @ObservationIgnored public var onDeleteAsked: @MainActor (String) -> Void = { _ in }

  /// Whether the chat was a whistle when the whistle features stream last started, nil before it
  /// started, and the stream's job.
  /// The chats that cannot send until somebody has paid, set by the shell.
  @ObservationIgnored public var observePaymentNotices: (@Sendable () -> AsyncStream<Set<String>>)?
  @ObservationIgnored var paymentNoticeJob: Task<Void, Never>?

  @ObservationIgnored var followedIsWhistle: Bool?
  @ObservationIgnored var whistleSupportJob: Task<Void, Never>?
  /// The job that holds a whistle thread's link open and follows its state.
  @ObservationIgnored var whistleLinkJob: Task<Void, Never>?
  @ObservationIgnored var whistleBusyJob: Task<Void, Never>?
  /// The timer that turns a wait for Tor into a stalled one.
  @ObservationIgnored var torStallJob: Task<Void, Never>?
  @ObservationIgnored var followedLinkIsWhistle: Bool?
  @ObservationIgnored var whistleSupportFailed = false

  /// Whether the screen has appeared, so the chat has started loading.
  @ObservationIgnored var hasAppeared = false

  /// How many of the newest messages the chat holds: Android's `windowLimit`. It grows by a page
  /// near the oldest message, and falls back to one page when the user is back at the newest.
  @ObservationIgnored var windowLimit = ChatViewModel.windowPage

  /// The job that reads the conversation and the window together, which a new `windowLimit`
  /// replaces: Android's `flatMapLatest` over its `windowLimit` flow.
  @ObservationIgnored private var chatDataJob: Task<Void, Never>?

  /// Whether the chat has shown a value yet. Reading again for a new window keeps what is shown
  /// until the new window lands.
  @ObservationIgnored var hasChatData = false

  /// The jump that waits for the window to reach its target, and its ticket, which only the
  /// latest jump holds.
  @ObservationIgnored var jumpJob: Task<Void, Never>?
  @ObservationIgnored var jumpTicket = 0
  @ObservationIgnored var jumpArrival: WindowArrival?

  /// Whether the unread messages were looked at yet (only the first look counts, so a message
  /// that arrives while the chat is open never moves the line), and that lookup.
  @ObservationIgnored var hasLookedForUnread = false
  @ObservationIgnored var unreadLookup: Task<Void, Never>?
  /// The window is being grown for the "new messages" line, and must not shrink before the line
  /// is set.
  @ObservationIgnored var isHoldingUnread = false

  /// The lookup of quoted originals older than the window, and the ids it was made for.
  @ObservationIgnored private var quoteJob: Task<Void, Never>?
  @ObservationIgnored private var quoteLookup: Set<MessageRef> = []

  /// The pause and the scan of the search being run, which the next keystroke or change replaces.
  @ObservationIgnored var searchJob: Task<Void, Never>?

  /// What a search can match in the window last read, the ids and the texts of its messages; nil
  /// before the first. The scan reads the whole history, so it follows what a query can match: a
  /// message coming, going or being edited, not a status or a transfer's progress.
  @ObservationIgnored private var searchSignature: Int?

  /// `clock` times "Hold to record" and the voice note's progress; `makeMediaPlayer` drives the
  /// player `openAttachmentPlayerUseCase` opens, `AVAttachmentMediaPlayer` outside tests;
  /// `pickStaging`, the staging the attach sheet's pickers stage through, deletes the copy of each
  /// pick no selection holds any more; `photoEditor` opens a pending photo for the editor and writes
  /// the edited picture (A13).
  public init(
    conversationId: String,
    getChatMessagesUseCase: GetChatMessagesUseCase,
    getConversationByIdUseCase: any UseCase<
      String, AsyncThrowingStream<Conversation?, any Error>
    >,
    sendMessageUseCase: any UseCase<SendMessageParams, Message>,
    buildLinkPreviewUseCase: any UseCase<BuildLinkPreviewUseCase.Params, LinkPreview?>,
    getIncognitoKeyboardEnabledUseCase: any NoParamsSyncUseCase<Bool>,
    markMessagesAsReadUseCase: any UseCase<MarkMessagesAsReadParams, Void>,
    getGroupMembersUseCase: GetGroupMembersUseCase,
    getGroupSendersUseCase: GetGroupSendersUseCase,
    deleteConversationUseCase: DeleteConversationUseCase,
    setConversationMutedUseCase: SetConversationMutedUseCase,
    setConversationBlockedUseCase: SetConversationBlockedUseCase,
    setConversationDraftUseCase: SetConversationDraftUseCase,
    resendMessageUseCase: ResendMessageUseCase,
    closeWhistleUseCase: CloseWhistleUseCase,
    leaveGroupUseCase: LeaveGroupUseCase,
    removeGroupMemberUseCase: RemoveGroupMemberUseCase,
    renameGroupUseCase: RenameGroupUseCase,
    observeGroupAdminUseCase: ObserveGroupAdminUseCase,
    getGroupsWeWereRemovedFromUseCase: GetGroupsWeWereRemovedFromUseCase,
    sendAttachmentsUseCase: any UseCase<SendAttachmentsParams, Message>,
    observeWhistleAttachmentSupportUseCase: ObserveWhistleAttachmentSupportUseCase,
    hasSentWhistleImageUseCase: HasSentWhistleImageUseCase,
    classifyPickedAttachmentsUseCase: any UseCase<ClassifyPickedAttachmentsParams, ClassifiedPicks>,
    keepCapturedPhotoUseCase: KeepCapturedPhotoUseCase,
    discardCapturedPhotoUseCase: DiscardCapturedPhotoUseCase,
    startCameraVideoUseCase: any NoParamsUseCase<CameraVideoTarget?>,
    keepCameraVideoUseCase: any UseCase<String, KeptCameraVideo?>,
    discardCameraVideoUseCase: DiscardCameraVideoUseCase,
    downloadAttachmentUseCase: any UseCase<DownloadAttachmentParams, Bool>,
    cancelAttachmentSendUseCase: any UseCase<String, Bool>,
    cancelAttachmentDownloadUseCase: any UseCase<String, Bool>,
    observeAttachmentSendFailuresUseCase: any NoParamsSyncUseCase<
      AsyncStream<[String: AttachmentSendFailure]>
    >,
    observeVoiceRecordingUseCase: any NoParamsSyncUseCase<AsyncStream<VoiceRecordingState>>,
    startVoiceRecordingUseCase: any NoParamsUseCase<VoiceRecordingStart>,
    stopVoiceRecordingUseCase: any NoParamsUseCase<VoiceRecordingResult>,
    discardVoiceRecordingUseCase: any NoParamsSyncUseCase<Void>,
    setVoiceRecordingPausedUseCase: any UseCase<Bool, Void>,
    exportAttachmentUseCase: any UseCase<ExportAttachmentRequest, ExportAttachmentResult>,
    openAttachmentPlayerUseCase: OpenAttachmentPlayerUseCase,
    closeAttachmentPlayerUseCase: CloseAttachmentPlayerUseCase,
    getPlaybackSpeedUseCase: any NoParamsSyncUseCase<Float?>,
    setPlaybackSpeedUseCase: any SyncUseCase<Float, Void>,
    setChatTimerUseCase: any UseCase<SetChatTimerParams, TimerChange>,
    editMessageUseCase: any UseCase<EditMessageParams, EditOutcome>,
    reactions: MessageReactionsViewModel,
    pins: MessagePinsViewModel,
    reminders: NoteRemindersViewModel,
    scheduleMessageUseCase: ScheduleMessageUseCase,
    rescheduleMessageUseCase: RescheduleMessageUseCase,
    editScheduledMessageUseCase: EditScheduledMessageUseCase,
    sendScheduledNowUseCase: SendScheduledNowUseCase,
    cancelScheduledMessageUseCase: CancelScheduledMessageUseCase,
    whistleTransport: any WhistleTransport,
    whistleVoiceWarning: (any WhistleVoiceWarningRepository)? = nil,
    setGroupPictureUseCase: SetGroupPictureUseCase? = nil,
    makeAvatar: @escaping AvatarMaking = { _ in nil },
    makeMediaPlayer: @escaping @MainActor (AVPlayer) -> any AttachmentMediaPlayer = {
      AVAttachmentMediaPlayer(player: $0)
    },
    pickStaging: (any AttachmentPickStaging)? = nil,
    photoEditor: (any PhotoEditorRepository)? = nil,
    observeUpdateRequired: @escaping @Sendable () -> AsyncStream<UpdateRequired?> = {
      AsyncStream { $0.finish() }
    },
    observeWhistleBusy: @escaping @Sendable (String) -> AsyncStream<Int64?> = { _ in
      AsyncStream { $0.finish() }
    },
    observeOwnPicture:
      @escaping @Sendable () -> AsyncThrowingStream<
        AttachmentImageRef?, any Error
      > = { AsyncThrowingStream { $0.finish() } },
    observeChatSetup: @escaping @Sendable (String) -> AsyncStream<ChatSetup?> = { _ in
      AsyncStream { $0.finish() }
    },
    clock: any Clock<Duration> = ContinuousClock(),
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.conversationId = conversationId
    self.getChatMessagesUseCase = getChatMessagesUseCase
    self.getConversationByIdUseCase = getConversationByIdUseCase
    self.sendMessageUseCase = sendMessageUseCase
    self.buildLinkPreviewUseCase = buildLinkPreviewUseCase
    self.getIncognitoKeyboardEnabledUseCase = getIncognitoKeyboardEnabledUseCase
    self.markMessagesAsReadUseCase = markMessagesAsReadUseCase
    self.getGroupMembersUseCase = getGroupMembersUseCase
    self.getGroupSendersUseCase = getGroupSendersUseCase
    self.deleteConversationUseCase = deleteConversationUseCase
    self.setConversationMutedUseCase = setConversationMutedUseCase
    self.setConversationBlockedUseCase = setConversationBlockedUseCase
    self.setConversationDraftUseCase = setConversationDraftUseCase
    self.resendMessageUseCase = resendMessageUseCase
    self.closeWhistleUseCase = closeWhistleUseCase
    self.leaveGroupUseCase = leaveGroupUseCase
    self.removeGroupMemberUseCase = removeGroupMemberUseCase
    self.renameGroupUseCase = renameGroupUseCase
    self.observeGroupAdminUseCase = observeGroupAdminUseCase
    self.getGroupsWeWereRemovedFromUseCase = getGroupsWeWereRemovedFromUseCase
    self.sendAttachmentsUseCase = sendAttachmentsUseCase
    self.observeWhistleAttachmentSupportUseCase = observeWhistleAttachmentSupportUseCase
    self.hasSentWhistleImageUseCase = hasSentWhistleImageUseCase
    self.classifyPickedAttachmentsUseCase = classifyPickedAttachmentsUseCase
    self.keepCapturedPhotoUseCase = keepCapturedPhotoUseCase
    self.discardCapturedPhotoUseCase = discardCapturedPhotoUseCase
    self.startCameraVideoUseCase = startCameraVideoUseCase
    self.keepCameraVideoUseCase = keepCameraVideoUseCase
    self.discardCameraVideoUseCase = discardCameraVideoUseCase
    self.downloadAttachmentUseCase = downloadAttachmentUseCase
    self.cancelAttachmentSendUseCase = cancelAttachmentSendUseCase
    self.cancelAttachmentDownloadUseCase = cancelAttachmentDownloadUseCase
    self.observeAttachmentSendFailuresUseCase = observeAttachmentSendFailuresUseCase
    self.observeVoiceRecordingUseCase = observeVoiceRecordingUseCase
    self.startVoiceRecordingUseCase = startVoiceRecordingUseCase
    self.stopVoiceRecordingUseCase = stopVoiceRecordingUseCase
    self.discardVoiceRecordingUseCase = discardVoiceRecordingUseCase
    self.setVoiceRecordingPausedUseCase = setVoiceRecordingPausedUseCase
    self.exportAttachmentUseCase = exportAttachmentUseCase
    self.openAttachmentPlayerUseCase = openAttachmentPlayerUseCase
    self.closeAttachmentPlayerUseCase = closeAttachmentPlayerUseCase
    self.getPlaybackSpeedUseCase = getPlaybackSpeedUseCase
    self.setPlaybackSpeedUseCase = setPlaybackSpeedUseCase
    self.setChatTimerUseCase = setChatTimerUseCase
    self.editMessageUseCase = editMessageUseCase
    self.reactions = reactions
    self.pins = pins
    self.reminders = reminders
    self.scheduleMessageUseCase = scheduleMessageUseCase
    self.rescheduleMessageUseCase = rescheduleMessageUseCase
    self.editScheduledMessageUseCase = editScheduledMessageUseCase
    self.sendScheduledNowUseCase = sendScheduledNowUseCase
    self.cancelScheduledMessageUseCase = cancelScheduledMessageUseCase
    self.makeMediaPlayer = makeMediaPlayer
    self.pickStaging = pickStaging
    self.photoEditor = photoEditor
    self.observeUpdateRequired = observeUpdateRequired
    self.observeWhistleBusy = observeWhistleBusy
    self.observeOwnPicture = observeOwnPicture
    self.observeChatSetup = observeChatSetup
    self.whistleTransport = whistleTransport
    self.whistleVoiceWarning = whistleVoiceWarning
    self.setGroupPictureUseCase = setGroupPictureUseCase
    self.makeAvatar = makeAvatar
    self.clock = clock
    super.init(logCategory: .chat, globalErrorHandler: globalErrorHandler)
  }

  /// The screen's navigation. Each read subscribes anew; an event sent with no subscriber is
  /// dropped, as Android's navigation call goes nowhere with no screen.
  public var events: AsyncStream<ChatEvent> { eventSource.stream }

  /// One-shot confirmations and refusals (a whistle closed, a draft too long to send), as keys
  /// rather than resolved text, so the screen resolves them in the user's current language. An
  /// event sent with no subscriber is dropped, as Android's `replay = 0` keeps a rotation from
  /// toasting again.
  public var transientMessages: AsyncStream<L10nKey> { messageSource.stream }

  /// The screen has appeared: starts the chat the first time, as Android's `init` does, and does
  /// nothing on later calls.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    // Read once, as the chat opens; a setting that cannot be read keeps the keyboards of other
    // apps out
    state.incognitoKeyboard = (try? getIncognitoKeyboardEnabledUseCase()) ?? true
    reactions.onAppear()
    pins.onAppear()
    if !conversationId.isEmpty {
      observeChatData()
    } else {
      handleError(ChatStateError("Conversation ID is required"))
    }

    if !conversationId.isEmpty {
      observeGroupMembers()
      followWhistleAttachmentSupport()
      followPaymentNotice()
      followWhistleLink()
      observeAttachmentSendFailures()
      observeVoiceRecording()
      followUpdateRequired()
      followChatSetup()
    }
  }

  // MARK: Loading

  /// Observes the conversation and its messages together: Android's `combine` of the two flows
  /// behind `stateIn`, whose first value, no conversation and no messages, clears both loading
  /// flags before any row arrives.
  ///
  /// The messages are the newest `windowLimit` of them. A larger or smaller limit replaces this
  /// job with one that reads the new window; what the screen shows stays until that window lands.
  func observeChatData() {
    let isFirstRead = !hasChatData
    if isFirstRead {
      state.isLoadingConversation = true
      state.isLoadingMessages = true
    }
    chatDataJob?.cancel()

    chatDataJob = launchWithErrorHandling { [self] in
      do {
        let conversations = try await getConversationByIdUseCase(conversationId)
        let windows = getChatMessagesUseCase(conversationId: conversationId, limit: windowLimit)
        if isFirstRead {
          receiveChatData(conversation: nil, window: MessageWindow(messages: [], hasOlder: false))
        }
        try await collectCombined(conversations, windows) { [weak self] conversation, window in
          self?.receiveChatData(conversation: conversation, window: window)
        }
      } catch is CancellationError {
        // Expected when the screen goes away: no error banner
        log.debug("Chat data observation cancelled (navigation)")
        throw CancellationError()
      } catch {
        state.isLoadingConversation = false
        state.isLoadingMessages = false
        state.isLoadingOlder = false
        // Generic copy: the database's text can quote SQL, ids and content
        state.error = .errorUnknownError
        // No banner for chat loading errors: the screen shows its own error
        log.error("Failed to load chat data: \(errorTypeName(error))")
      }
    }
  }

  /// One value of the chat data observation.
  private func receiveChatData(conversation: Conversation?, window: MessageWindow) {
    let messages = window.messages
    hasChatData = true
    // The other side deleted the chat under us
    if conversation == nil, let gone = state.conversation { onConversationGone(gone) }
    state.conversation = conversation
    state.messages = messages
    state.hasOlderMessages = window.hasOlder
    // A page has landed once the window is as long as asked, or the history ended
    state.isLoadingOlder =
      state.isLoadingOlder && window.hasOlder && messages.count < windowLimit
    state.isLoadingConversation = false
    state.isLoadingMessages = false
    state.error = nil
    restoreDraft()
    deliverSharedInIfReady()
    jumpArrival?.windowChanged(to: messages)
    refreshQuotedOriginals(messages)
    leaveEditIfGone(messages, conversation)
    var signature = Hasher()
    for message in messages {
      signature.combine(CodeUnitKey(message.id))
      signature.combine(CodeUnitKey(message.content))
    }
    let searchable = signature.finalize()
    if searchable != searchSignature {
      searchSignature = searchable
      refreshSearchForNewMessages()
    }
    followWhistleAttachmentSupport()
    followWhistleLink()

    // Mark messages as read when entering chat
    if conversation != nil {
      markUnreadMessagesAsRead(messages)
    }
  }

  /// A quote names its original by sender and id. One in the window is found there; one older than
  /// the window is looked up in the stored history, so it can be tapped and jumped to, and one that
  /// is not stored (deleted) stays unavailable. A quote with no sender names nothing and is left
  /// unavailable. Looks again only when the set of missing references changes: nyx-android's
  /// `refreshQuotedOriginals`.
  private func refreshQuotedOriginals(_ messages: [Message]) {
    let inWindow = Set(messages.map(\.ref))
    var missing = Set<MessageRef>()
    for message in messages {
      if let reply = message.replyTo, !KotlinText.isBlank(reply.senderId) {
        let ref = MessageRef(senderId: reply.senderId, wireId: reply.id)
        if !inWindow.contains(ref) { missing.insert(ref) }
      }
    }
    if missing == quoteLookup { return }
    quoteLookup = missing
    quoteJob?.cancel()
    if missing.isEmpty {
      state.olderQuoted = [:]
      return
    }
    quoteJob = launchWithErrorHandling { [self] in
      do {
        state.olderQuoted = try await getChatMessagesUseCase.resolveQuoted(
          conversationId: conversationId, refs: missing)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.error("Failed to look up quoted messages: \(errorTypeName(error))")
      }
    }
  }

  /// Load conversation and messages data (for retry).
  func loadChatData() {
    observeChatData()
  }

  /// Picks `messageId` as the message the next text replies to.
  ///
  /// The quote is read from the stored row: its kind from the first attachment, its text from the
  /// content, which is the caption of an attachment message. Ignored where a reply cannot be sent
  /// and for a message that is not here (a system row, or one deleted since).
  public func startReply(_ messageId: String) {
    guard state.canReply else { return }
    guard
      let original = state.messages.first(where: {
        KotlinText.equals($0.id, messageId) && $0.type != .system
      })
    else { return }
    // The quote names the original by the DID and id it travelled under, which the peers know it by.
    state.replyingTo = quote(of: original)
    state.replyingToMessageId = original.id
  }

  func quote(of original: Message) -> ReplyTo {
    ReplyTo(
      id: original.wireId,
      senderId: original.wireSenderId,
      kind: replyKindOf(original),
      text: MessageText.hasText(original.content)
        ? ReplyToCodec.snippetOf(original.content) : nil)
  }

  /// Drops the pending reply; the draft stays.
  public func cancelReply() {
    state.replyingTo = nil
  }

  // MARK: Edit mode

  /// What the composer held when edit mode began, put back when it ends.
  struct DraftBeforeEdit {
    var text: String
    var replyingTo: ReplyTo?
    var replyingToMessageId: String?
  }

  @ObservationIgnored var draftBeforeEdit: DraftBeforeEdit?

  // MARK: Draft of the chat

  /// What the conversation's row holds as the draft.
  struct StoredDraft: Equatable {
    var text: String?
    var replyToId: String?
  }

  /// The row's draft as last read or written, and whether the first read has been applied: the
  /// composer is not saved before, or an empty field would erase the stored draft.
  @ObservationIgnored var storedDraft = StoredDraft()
  @ObservationIgnored var draftRestored = false
  /// The stored reply is being looked up; until it is in the composer the draft keeps it as stored.
  @ObservationIgnored var replyRestoring = false

  /// The pause before the draft is written, which the next change replaces.
  @ObservationIgnored var draftSaveJob: Task<Void, Never>?

  // MARK: Link preview of the draft

  /// The load of the preview of the draft's first link, waiting out the debounce first.
  @ObservationIgnored var linkPreviewJob: Task<Void, Never>?

  /// What each link of this draft came to, a miss as nil, so a link is loaded once per draft.
  @ObservationIgnored var loadedPreviews: [CodeUnitKey: LinkPreview?] = [:]

  /// The links of this draft whose preview the user closed.
  @ObservationIgnored var dismissedPreviews: Set<CodeUnitKey> = []

  /// False while the chat is stopped: nothing is marked read then.
  var screenVisible = true

  /// False while the chat's screen is covered or gone, whatever the app does.
  var screenShown = true

  /// The screen has gone for good, after `clear()` cancelled the jobs. The selection goes with the
  /// screen, so a camera frame it still holds leaves memory here rather than waiting for the app
  /// lock, and a pick's copy goes, as does a pick still being read; the voice note playing in this
  /// chat, if any, is closed here, since nothing else holds its player once the screen is gone;
  /// the pending voice note is discarded, and a recording this screen started is ended and
  /// deleted.
  override public func onCleared() {
    super.onCleared()
    flushDraft()
    reactions.clear()
    pins.clear()
    for item in state.pendingAttachments where item.isKeptByApp {
      discardCaptured(item)
    }
    discardPicks(state.pendingAttachments.filter { !$0.isKeptByApp }.map(\.sourceUri))
    for picks in picksBeingRead.values { discardPicks(picks) }
    picksBeingRead = [:]
    editing = nil
    isSavingEdit = false
    for wait in sharedInWaiting.values {
      wait.timeout?.cancel()
      discardPicks(wait.content.media + wait.content.documents)
    }
    sharedInWaiting = [:]
    voicePlayback.stop()
    isCleared = true
    voiceDraft?.discard()
    voiceDraft = nil
    voiceMeter.clear()
    if ownsVoiceRecording {
      do {
        try discardVoiceRecordingUseCase()
      } catch {
        log.warning("Voice recording not discarded: \(errorTypeName(error))")
      }
    }
  }
}
