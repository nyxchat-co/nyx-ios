import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol

/// One row of the group member list.
public struct GroupMemberUi: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var groupDid: String
  public var name: String
  public var isSelf: Bool
  /// We created the group and may remove this member (`docs/protocols/groups.md`, "Leaving and
  /// removal"): never on our own row, and never in a group we did not create.
  public var canRemove: Bool
  /// The picture of the contact an invite tied to the member, nil for a letter avatar.
  public var picture: AttachmentImageRef?
  /// What colours the member's generated avatar (`GroupMember.avatarSeed`); our own row takes the
  /// seed of our own avatar.
  public var avatarSeed: String

  public init(
    groupDid: String, name: String, isSelf: Bool, canRemove: Bool = false,
    picture: AttachmentImageRef? = nil, avatarSeed: String? = nil
  ) {
    self.groupDid = groupDid
    self.name = name
    self.isSelf = isSelf
    self.canRemove = canRemove
    self.picture = picture
    self.avatarSeed = avatarSeed ?? (isSelf ? AvatarGradient.ownSeed : groupDid)
  }

  // Fixed text only: the DID and the name are what this app keeps out of logs
  public var description: String { "GroupMemberUi(isSelf=\(isSelf), canRemove=\(canRemove))" }

  public var debugDescription: String { description }
}

/// The message the composer is editing: its local id and its text as it stood when edit mode
/// began, which tells a changed draft from an unchanged one.
public struct EditingMessage: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var messageId: String
  public var original: String

  public init(messageId: String, original: String) {
    self.messageId = messageId
    self.original = original
  }

  // The words of a message
  public var description: String { "EditingMessage(redacted)" }

  public var debugDescription: String { description }
}

/// The sheet of the scheduled send that is up on the chat screen.
public enum ScheduleSheet: Hashable, Sendable {
  /// The time of the draft in the composer, from a long press on Send.
  case draft
  /// The menu of a scheduled message: edit text, change time, send now, delete.
  case menu(String)
  /// The text of a scheduled message.
  case editText(String)
  /// The time of a scheduled message.
  case changeTime(String)
}

/// The state of the chat screen.
public struct ChatUiState: Sendable {
  public var conversation: Conversation?
  public var messages: [Message] = []
  public var isLoadingMessages = false
  public var isLoadingConversation = false
  /// The user's "Incognito keyboard" setting, read when the chat opened: an ordinary chat's
  /// composer blocks the keyboards of other apps and does not autocorrect, as a whistle's always
  /// does. Read as on when the setting cannot be read.
  public var incognitoKeyboard = false
  /// The mediator no longer takes this build's messages (`WebSocketRepository.updateRequired`), so
  /// the composer is off and a send is held until the app is updated. Reading and receiving carry
  /// on.
  public var isSendingHeld = false
  /// The last message could not leave because nobody has paid for the recipient and this account
  /// has no token to pay with: the composer says the chat can be answered once the contact writes.
  public var needsSubscription = false
  /// The whistle's link waits for Tor: a message of the thread is saved and goes once Tor is
  /// ready (`WhistleLinkState.waitingForTor`).
  public var isWhistleWaitingForTor = false
  /// When the organisation, which answered the open busy, is asked again (epoch ms); nil when the
  /// whistle waits on no such answer.
  public var whistleBusyRetryAt: Int64?
  /// The wait for Tor has gone on for `AppConstants.Whistle.torStalledAfter`: the banner offers the
  /// way to the Tor settings.
  public var isWhistleTorStalled = false
  /// Messages older than the window are stored: the list asks for another page near its oldest.
  public var hasOlderMessages = false
  /// Whether the list starts with the end-to-end encryption notice: the conversation has loaded and
  /// its oldest message is in the window, so the notice sits above the first message and not above
  /// a window that older messages still continue. Direct, group and whistle chats alike.
  public var showsEncryptionNotice: Bool {
    conversation != nil && !isLoadingMessages && !hasOlderMessages
  }
  /// A page of older messages has been asked for and has not landed.
  public var isLoadingOlder = false
  /// Originals quoted by messages in the window that exist but are older than the window, with
  /// their local ids: their quotes can be tapped.
  public var olderQuoted: [MessageRef: String] = [:]
  /// A jump to an older message is waiting for the window to reach it: a bar shows at the top.
  public var isJumping = false
  /// The first message that was unread when the chat opened, and how many were: the "new
  /// messages" line stands above it until the chat is left. Nil when nothing was unread.
  public var unreadAnchor: UnreadAnchor?
  /// The message the next text will reply to, with the quote it will carry; nil while none is
  /// picked. Cleared by a text send and by an attachment or voice send, which carry no reply.
  public var replyingTo: ReplyTo?
  /// The local id of the message `replyingTo` quotes, which the chat's draft keeps; meaningful only
  /// while `replyingTo` is set.
  public var replyingToMessageId: String?
  /// The preview of the first https link in the draft, loading, ready or closed by the user; nil
  /// while there is none to show. Never set in a whistle thread, where no preview is built. It
  /// leaves with the link, and with every send.
  public var linkPreviewDraft: LinkPreviewDraft?
  /// The message of ours the composer is editing, nil while it writes a new one. In edit
  /// mode the field holds the text being changed, Send saves it, and the attach control, the mic,
  /// a reply and the draft the composer held before wait for it to end.
  public var editing: EditingMessage?
  public var messageSendingState: OperationState<Message> = .idle
  public var messageInput = "" {
    // The mentions follow the text through every change, a clear and a restored draft included
    didSet {
      mentionDrafts = MentionDraft.following(mentionDrafts, from: oldValue, to: messageInput)
    }
  }
  /// The members picked from the list into `messageInput`, at the offsets of its `@Name`s.
  public var mentionDrafts: [Mention] = []
  /// The string of the in-screen load error: a key of the catalog, never a failure's text.
  public var error: L10nKey?
  /// The message to scroll to, from a jump (`ChatViewModel.jumpToMessage`).
  public var scrollToMessageId: String?
  /// Counts the jumps that may repeat (a tap on a quote). The list tells a new jump to a message
  /// it has already scrolled to from the screen handing the same target over again.
  public var scrollJumpTicket = 0
  /// Group chats only; empty for one-to-one conversations.
  public var groupMembers: [GroupMember] = []
  /// Our own picture, for our row of the member list.
  public var ownPicture: AttachmentImageRef?
  /// Group chats only: every member the group has listed, those who left included, for naming
  /// senders.
  public var groupSenders: [GroupMember] = []
  public var showMembersSheet = false
  /// The overflow menu raised by the header's "more options" button, and its delete confirmation.
  public var showChatMenu = false
  /// The disappearing-messages choice (Off, 5 minutes, 1 hour, 1 day, 1 week) is up.
  public var showTimerSheet = false
  /// The sheet that asks how long to mute the chat for is up.
  public var showMuteSheet = false
  /// The composer's "View once" switch. While it is on the composer takes neither a caption nor
  /// another item, and only the user turns it off: see `viewOnceHoldsSend`.
  public var viewOnce = false
  public var showDeleteConfirmation = false
  /// The question "Block <name>?" is up.
  public var showBlockConfirmation = false
  public var showReportSheet = false
  /// A delete for everyone of a whistle whose organisation could not be asked: nothing was deleted.
  public var showDeleteUnreachable = false
  /// The delete waits for the organisation of a whistle: a spinner covers the screen.
  public var showDeleteProgress = false
  /// Whistles only: the "close whistle" confirmation and the request it fires.
  public var showCloseWhistleConfirmation = false
  public var isClosingWhistle = false
  /// Groups only: the "leave group" confirmation and the leave it starts.
  public var showLeaveGroupConfirmation = false
  public var isLeavingGroup = false
  /// Groups only (`docs/protocols/groups.md`, "Leaving and removal" and "Handing the group over"):
  /// who administers the group, whom the admin picked in the leave sheet, whether the admin removed
  /// us, the member whose removal waits for its confirmation, and the removal it starts.
  public var groupAdmin = GroupAdmin()
  public var chosenSuccessorDid: String?
  public var wasRemovedFromGroup = false
  /// Why this linked device cannot write in the chat yet, or nil.
  public var chatSetup: ChatSetup?
  /// Whether the chat of `chatSetup` can be asked for on this device.
  public var chatSetupOffered = false
  /// The word on `chatSetup` is up: at the first opening of the chat, and whenever the person asks
  /// from its menu.
  public var showChatSetup = false
  public var memberPendingRemoval: GroupMemberUi?
  public var isRemovingMember = false
  /// Send was pressed on a whistle draft over `messageLimit`. The draft stays, and the composer
  /// says why nothing left; the next edit clears it. A direct or group draft over the chat byte
  /// budget is told through `ChatViewModel.transientMessages` instead, as those composers have no
  /// footer.
  public var messageTooLong = false
  /// The scheduled send's sheet that is up, if any.
  public var scheduleSheet: ScheduleSheet?
  /// The attach sheet (camera, photos, files) is up.
  public var showAttachSheet = false
  /// The in-app camera covers the chat.
  public var showCamera = false
  /// What the composer holds to send with the next message, in the order picked. A picked photo
  /// carries its own "send as file" (`PendingAttachment.sendAsFile`).
  public var pendingAttachments: [PendingAttachment] = []
  /// Picks are being staged after their picker closed, or read for their kind; the sheet's
  /// decision is not in yet.
  public var isAddingAttachments = false
  /// The voice note playing or paused in this chat, if any (`docs/protocols/attachments.md`, "On
  /// the device"): one at a time, so a second tap elsewhere replaces it. Nil while nothing is open,
  /// and again once the app lock has released the player under the screen.
  public var voicePlayback: PlaybackUi?
  /// Why each attachment message of this process failed for good, by message id
  /// (`docs/protocols/attachments.md`), for the line a failed bubble shows beside Retry. Empty
  /// after a process restart: the transfer layer keeps the reasons in memory only.
  public var attachmentSendFailures: [String: AttachmentSendFailure] = [:]
  /// A voice note is being recorded from the composer's mic (`docs/protocols/attachments.md`, "On
  /// the device"): how long so far, which the pill shows in place of the field. Nil while none is.
  public var voiceRecordingMs: Int64?
  /// Whether the recording is held under a finger, locked hands-free or paused; the pill and the
  /// mic follow it.
  public var voiceCapture: VoiceCapture = .idle
  /// The loudness of the last moments of the recording, 0 to `AttachmentUi.maxLevel`, for the
  /// locked bar's waveform.
  public var voiceLevels: [Int] = []
  /// The recorded voice note the composer holds to send, alone, with the draft as its caption
  ///; nil while it holds none. The draft and its key stay in the view model.
  public var pendingVoiceNote: PendingVoiceNote?
  /// The mic was only tapped: "Hold to record" shows under the composer for a moment.
  public var showVoiceHoldHint = false
  /// Whether the first-use warning of a voice note in a whistle is up.
  public var showsVoiceWarningDialog = false
  /// Whistle threads only: what the thread's organisation takes from the source, its
  /// `whistle_features` record (`docs/protocols/attachments.md`), as observed; nil before it has
  /// been read and in every other conversation. It decides `attachAvailability` and
  /// `voiceAvailability` there.
  public var whistleAttachmentSupport: PeerAttachmentSupport?
  /// Whistle threads only: the warnings Send is waiting on, the one on screen first. Empty
  /// while none is up. Nothing has left while any remains: Cancel on any of them sends nothing and
  /// keeps the selection.
  public var whistleConfirmations: [WhistleConfirmation] = []
  /// In-conversation search is open: the header and composer give way to the search bar.
  public var isSearching = false
  /// What the search field holds, as typed.
  public var searchQuery = ""
  /// The query `searchMatchIds` answers. It trails `searchQuery` by the debounce, and the bubbles
  /// highlight this one so a mark never describes a different query than the count beside it.
  public var searchedQuery = ""
  /// Ids of the messages matching `searchedQuery`, newest first.
  public var searchMatchIds: [String] = []
  /// Position of the current match in `searchMatchIds`; 0 is the newest.
  public var searchIndex = 0

  public init(
    conversation: Conversation? = nil,
    messages: [Message] = [],
    isLoadingMessages: Bool = false,
    isLoadingConversation: Bool = false,
    messageInput: String = "",
    groupMembers: [GroupMember] = [],
    groupSenders: [GroupMember] = [],
    isLeavingGroup: Bool = false,
    pendingAttachments: [PendingAttachment] = []
  ) {
    self.conversation = conversation
    self.messages = messages
    self.isLoadingMessages = isLoadingMessages
    self.isLoadingConversation = isLoadingConversation
    self.messageInput = messageInput
    self.groupMembers = groupMembers
    self.groupSenders = groupSenders
    self.isLeavingGroup = isLeavingGroup
    self.pendingAttachments = pendingAttachments
  }

  /// Whether there is enough to show the chat.
  public var isReady: Bool {
    conversation != nil && !isLoadingMessages && !isLoadingConversation
  }

  /// The messages oldest first, by timestamp; messages of the same timestamp keep their order, as
  /// Kotlin's stable `sortedBy` keeps them.
  public var sortedMessages: [Message] {
    messages.enumerated()
      .sorted { lhs, rhs in
        lhs.element.timestamp != rhs.element.timestamp
          ? lhs.element.timestamp < rhs.element.timestamp : lhs.offset < rhs.offset
      }
      .map(\.element)
  }

  /// The other participant's name, for the header of a direct conversation.
  public var otherParticipant: String? {
    conversation?.peerName
  }

  public var isGroup: Bool { conversation?.type == .group }

  public var isWhistle: Bool { conversation?.type == .whistle }

  /// The conversation is the note to self: no peer, nothing sent. The header names it in the user's
  /// language (`headerTitle` has no name for it), and it has no info screen, timer or verification
  /// to open.
  public var isNoteToSelf: Bool { conversation?.isNoteToSelf == true }

  /// Received items may leave the app from this chat (`docs/protocols/attachments.md`, "On the
  /// device"): a direct or group conversation, once its row has loaded; never a whistle thread, and
  /// nothing before the row says which it is.
  public var canExportAttachments: Bool { conversation != nil && !isWhistle }

  /// The organisation has not accepted yet. The first message is queued until the accept names a
  /// thread DID (the open carries no text), and the composer stays off until then; the repository
  /// would queue anything else the same way (`docs/protocols/whistles.md`, "Handshake messages").
  public var isWhistlePending: Bool { isWhistle && conversation?.status == .pending }

  /// Where this device's invitation to the other person stands, or nil once they accepted or for
  /// any other conversation (`Conversation.pendingConnectionState(now:)`). The composer stays off
  /// until the accept: nothing sent before it would be read.
  public var pendingConnection: PendingConnectionState? {
    conversation?.pendingConnectionState(now: SystemClock().currentTimeMillis)
  }

  /// Either side closed the whistle. History stays readable; sending does not.
  public var isWhistleClosed: Bool { isWhistle && conversation?.status == .closed }

  /// We left this group (`docs/protocols/groups.md`, "Leaving and removal"). History stays
  /// readable; sending does not, as in a closed whistle.
  public var isGroupLeft: Bool { isGroup && conversation?.status == .closed }

  /// The group is closed because its creator removed us (`docs/protocols/groups.md`, "Leaving and
  /// removal"), not because we left: the same closed group as `isGroupLeft`, told apart only in
  /// what it says.
  public var isGroupRemoved: Bool { isGroupLeft && wasRemovedFromGroup }

  /// Whether a message that failed to send can be retried: not in a closed whistle or a group we
  /// left, which take nothing new. Their failed messages stay FAILED, with no retry offered.
  public var canRetrySend: Bool { !isWhistleClosed && !isGroupLeft && chatSetup == nil }

  /// Whether the composer accepts anything.
  ///
  /// Gated on the whistle states, on a group we left and on a connection the other person has not
  /// accepted: a DIRECT conversation is PENDING until the other person accepts the invite as well,
  /// and the INVITE-ACCEPT is what binds the two sides' DIDs, so a message sent before it would
  /// not be routed to a conversation on the other device.
  public var canSendMessage: Bool {
    !isWhistlePending && !isWhistleClosed && !isGroupLeft && pendingConnection == nil
      && !isSendingHeld && !isBlocked && chatSetup == nil
  }

  /// The match the list is parked on, or nil when there is none.
  public var currentSearchMatchId: String? {
    searchMatchIds.indices.contains(searchIndex) ? searchMatchIds[searchIndex] : nil
  }

  /// Older matches lie further along `searchMatchIds`.
  public var canSearchOlder: Bool { searchIndex < searchMatchIds.count - 1 }

  public var canSearchNewer: Bool { searchIndex > 0 }

  /// The query was searched and nothing matched; false while the debounce is still running.
  public var searchHasNoResults: Bool {
    !KotlinText.isBlank(searchedQuery)
      && KotlinText.equals(searchedQuery, KotlinText.trim(searchQuery)) && searchMatchIds.isEmpty
  }

  /// Whether a swipe or an action may start a reply: the conversation takes a message and the
  /// search bar does not cover the composer. A closed whistle and a group we left show no
  /// composer.
  public var canReply: Bool { showsComposer && canSendMessage && !isSearching && !isEditing }

  /// The composer is in edit mode (`editing`).
  public var isEditing: Bool { editing != nil }

  /// Whether the composer is on screen at all.
  ///
  /// False until the conversation row has loaded, and for a conversation that no longer exists:
  /// until the row says what kind of conversation this is, a composer could be one that must
  /// never show (a closed whistle's) or an enabled one over a thread that cannot take a message.
  ///
  /// False for a closed whistle and for a group we left. Nothing can be sent there again, so the
  /// field and its character counter leave rather than sit inert under the thread; the banner says
  /// why, and the message list takes their room back. A pending whistle keeps its composer,
  /// disabled through `canSendMessage`, because acceptance opens it. False too while a linked
  /// device cannot write in the chat yet (`chatSetup`); its draft is kept meanwhile.
  ///
  /// The predicate tests the row rather than `isLoadingConversation` because the chat data
  /// observation's first value clears both loading flags before any row arrives.
  public var showsComposer: Bool {
    conversation != nil && !isWhistleClosed && !isGroupLeft && !isBlocked && chatSetup == nil
  }

  /// The most text one message may carry here, in characters, or nil where no character limit
  /// applies.
  ///
  /// Whistle threads only: the organisation gateway ACKs and drops a basic message over 16 000
  /// characters with no receipt, before it even looks the thread up (`docs/protocols/whistles.md`,
  /// "Messages, receipts and the ratchet", the same limit as `open` text in the protocol). Direct
  /// and group chats have no character limit and no counter; their text is held only to
  /// `MessageText.maxChatTextBytes`, which `ChatViewModel.sendMessage()` checks when Send is
  /// pressed.
  public var messageLimit: Int? { isWhistle ? MessageText.maxWhistleTextLength : nil }

  /// The length of the body the draft would leave as, in UTF-16 units.
  ///
  /// Trimmed as `ChatViewModel.sendMessage()` trims it, then measured without U+0000, which the
  /// repository removes when it packs the body (`MessageText.wireLength`). The stored row keeps the
  /// text as typed; this counts what reaches the gateway. Zero when the draft holds only U+0000 and
  /// whitespace, because such a draft is never sent.
  public var messageCharacterCount: Int {
    let content = KotlinText.trim(messageInput)
    return MessageText.hasText(content) ? MessageText.wireLength(content) : 0
  }

  public var isMessageOverLimit: Bool {
    messageLimit.map { messageCharacterCount > $0 } ?? false
  }

  /// Whether the draft has anything to send and fits: what shows the Send button. With attachments
  /// pending the text is their caption, which may be empty; a caption over its own limit
  /// (`AppConstants.Validation.maxMessageLength`) is refused when Send is pressed, with the draft kept.
  public var canSendDraft: Bool {
    if let editing {
      // Saving an edit needs a text that differs from the message's own
      return messageCharacterCount > 0
        && !KotlinText.equals(KotlinText.trim(messageInput), KotlinText.trim(editing.original))
    }
    return (messageCharacterCount > 0 || hasPendingAttachments || pendingVoiceNote != nil)
      && !isMessageOverLimit && !isRecordingVoice && !viewOnceHoldsSend
  }

  public var hasPendingAttachments: Bool { !pendingAttachments.isEmpty }

  /// Whether the draft can be scheduled instead of sent (a long press on Send): it can be sent, the
  /// chat takes a scheduled message, and neither an edit is open nor a voice note held (that goes
  /// at once).
  public var canScheduleDraft: Bool {
    canSendDraft && canSendMessage && editing == nil && pendingVoiceNote == nil
      && ScheduleRules.takes(conversation)
  }

  /// The message `id` while it waits for its time on this device.
  public func scheduledMessage(_ id: String) -> Message? {
    messages.first { KotlinText.equals($0.id, id) && $0.status == .scheduled }
  }

  /// The draft's link preview as the composer shows it: not one the user closed, and none while an
  /// attachment or a voice note is held, since an attachment message carries no preview.
  public var composerLinkPreview: LinkPreviewDraft? {
    guard let draft = linkPreviewDraft else { return nil }
    if case .dismissed = draft { return nil }
    return hasPendingAttachments || pendingVoiceNote != nil ? nil : draft
  }

  /// Whether the composer offers its attach control. A whistle thread goes by its own record, and
  /// hides the control while that record takes neither photos nor documents.
  public var attachAvailability: AttachmentSendAvailability {
    if isEditing { return .hidden }
    if isWhistle {
      return AttachmentSendAvailability.ofWhistle(conversation, support: whistleAttachmentSupport)
    }
    return AttachmentSendAvailability.of(conversation)
  }

  /// Whether a voice note is being recorded (`voiceRecordingMs`).
  public var isRecordingVoice: Bool { voiceRecordingMs != nil }

  /// Whether this conversation takes a voice note from the mic: as for the attach control. In a
  /// whistle thread, while its record receives `voice`.
  public var voiceAvailability: AttachmentSendAvailability {
    if isWhistle {
      return AttachmentSendAvailability.ofWhistle(
        conversation, support: whistleAttachmentSupport,
        kinds: AttachmentSendAvailability.voiceKinds)
    }
    return AttachmentSendAvailability.of(conversation)
  }

  /// Whether the mic stands where Send does: the conversation takes a voice note, and the draft has
  /// no text, nothing selected and no pick still being staged or read, so Send replaces it as soon
  /// as there is text or a pick. A recording under way keeps it.
  public var showsVoiceRecorder: Bool {
    isRecordingVoice
      || (!isEditing && canSendMessage && voiceAvailability == .available
        && messageCharacterCount == 0
        && !hasPendingAttachments && !isAddingAttachments && pendingVoiceNote == nil)
  }

  /// Whether the composer offers videos, from the photo picker and the camera's video mode, and
  /// takes one: in every conversation but a whistle thread.
  public var offersVideo: Bool { !isWhistle }

  /// Whether the attach sheet offers the camera and the photo picker: wherever the control opens,
  /// except in a whistle thread whose record does not receive `image`.
  public var offersPhotos: Bool {
    !isWhistle
      || AttachmentSendAvailability.offersInWhistle(
        .image, in: conversation, support: whistleAttachmentSupport)
  }

  /// Whether the attach sheet offers the document picker: wherever the control opens, except in a
  /// whistle thread whose record does not receive `file`.
  public var offersFiles: Bool {
    !isWhistle
      || AttachmentSendAvailability.offersInWhistle(
        .file, in: conversation, support: whistleAttachmentSupport)
  }

  /// Whether a picked photo's chip offers "Send as file". Never in a whistle thread, where
  /// every photo is re-encoded and the original goes only as a document, with its warning.
  /// Nor while "View once" is on, which a file cannot be.
  public var offersSendAsFile: Bool { !isWhistle && !viewOnce }

  /// The warning on screen of those Send is waiting on in a whistle thread, if any.
  public var whistleConfirmation: WhistleConfirmation? { whistleConfirmations.first }

  /// Where the pending voice note stands while it is the one open in the chat's player: the
  /// published playback, narrowed to the note's id. Nil when it is not open, or plays another.
  public var pendingVoicePlayback: PlaybackUi? {
    guard let note = pendingVoiceNote, let playback = voicePlayback,
      playback.attachmentId == note.id
    else { return nil }
    return playback
  }

  /// A sheet or a confirmation of the chat is on screen, which the screen blurs its content
  /// behind: the attach sheet, the scheduled send's sheets, a whistle warning, the members sheet, the removal and the leave
  /// confirmations, the chat menu, the timer sheet, and the close-whistle and the delete
  /// confirmations. The export menu has its own state (`AttachmentExportUi.isModalVisible`).
  public var isAnyModalShowing: Bool {
    showAttachSheet || scheduleSheet != nil || whistleConfirmation != nil || showMembersSheet
      || memberPendingRemoval != nil || showLeaveGroupConfirmation || showChatMenu
      || showTimerSheet || showMuteSheet || showCloseWhistleConfirmation || showDeleteConfirmation
      || showBlockConfirmation || showReportSheet || showDeleteUnreachable || showDeleteProgress
      || showsVoiceWarningDialog || isChatSetupShowing
  }

  /// The word on `chatSetup` is on screen: never in the chat of a blocked contact.
  public var isChatSetupShowing: Bool { showChatSetup && chatSetup != nil && !isBlocked }

  /// Whether the chat's menu offers to use it on this device: not while an ask is on its way.
  public var canAskForChat: Bool {
    chatSetupOffered && chatSetup != nil && chatSetup != .settingUp && !isBlocked
  }

  /// Whether the held voice note's chip says "Your voice can identify you": in a whistle
  /// thread, with every voice note, for as long as the composer holds it before it is sent.
  public var showsVoiceWarning: Bool { isWhistle && pendingVoiceNote != nil }

  /// Whether anything that tells the other side is offered. Not in a chat this linked device cannot
  /// write in yet (`chatSetup`): a reaction, a pin, a delete for everyone, a leave or a call would
  /// look done here and reach nobody. What only reads, and a delete here, stay.
  public var takesActions: Bool { chatSetup == nil }

  /// The conversation as the rules of those actions read it: none where they are not offered.
  public var actingConversation: Conversation? { takesActions ? conversation : nil }

  /// The disappearing-messages timer is offered in a live direct chat or group; never in a whistle
  /// thread, and not once a group is left or the chat closed.
  public var canSetTimer: Bool {
    guard let conversation = actingConversation else { return false }
    return (conversation.type == .direct || conversation.type == .group)
      && conversation.status == .active
  }

  /// The chat's timer in seconds, 0 for off.
  public var timerSecs: Int { conversation?.disappearSecs ?? 0 }

  /// "View once" is offered for exactly one photo or video sent as such, with no text and no voice
  /// note, in a direct chat or group.
  public var viewOnceOffered: Bool {
    guard pendingAttachments.count == 1, let held = pendingAttachments.first else { return false }
    return (held.kind == .image || held.kind == .video) && !held.sendAsFile
      && pendingVoiceNote == nil && !MessageText.hasText(messageInput)
      && (conversation?.type == .direct || conversation?.type == .group)
  }

  /// Whether the "View once" row shows: while it is offered, and while it is on, so it is never on
  /// unseen.
  public var showsViewOnce: Bool { viewOnceOffered || viewOnce }

  /// "View once" is on for a selection that cannot go view-once, as when a share or a slow pick
  /// lands after it was turned on. Send waits until the user turns it off or removes what is in the
  /// way, so the photo never leaves as one that stays.
  public var viewOnceHoldsSend: Bool { viewOnce && !viewOnceOffered }

  /// The contact of this one-to-one chat is blocked: the composer gives way to a bar that offers
  /// to unblock.
  public var isBlocked: Bool { conversation?.blocked == true }

  /// Blocking is offered in a live one-to-one chat with a person.
  public var canBlock: Bool { conversation?.hasContactInfo == true }

  /// Reporting is offered in a chat with a person and in a group, not in a whistle thread or the
  /// note to self.
  public var canReport: Bool { conversation?.type == .direct || conversation?.type == .group }

  /// Closing is offered on a live whistle only: a closed one has nothing left to close.
  public var canCloseWhistle: Bool { isWhistle && !isWhistleClosed && !isClosingWhistle }

  /// Leaving is offered on an ACTIVE group only: a group we left has nothing left to leave.
  public var canLeaveGroup: Bool {
    isGroup && actingConversation?.status == .active && !isLeavingGroup
  }

  /// Whether we are the group's admin: the removal of a member and the group's name and picture are
  /// the admin's.
  public var isGroupCreator: Bool { groupAdmin.isUs }

  /// What leaving asks of the admin, nil when leaving takes the admin away from nobody.
  public var leaveAsAdmin: LeaveAsAdmin? {
    LeaveAsAdmin.asked(
      of: groupAdmin,
      members: members.map { SuccessorCandidate(groupDid: $0.groupDid, name: $0.name) },
      chosen: chosenSuccessorDid)
  }

  /// A removal by an admin who was handed the group does not reach a member on an old version, other
  /// than the one removed.
  public var removalMissesSomeone: Bool {
    guard groupAdmin.handedToUs, groupAdmin.onMainDevice else { return false }
    let removed = memberPendingRemoval?.groupDid
    return groupAdmin.unable.contains { did in
      removed.map { !KotlinText.equals(did, $0) } ?? true
    }
  }

  /// Removing a member is offered to the group's admin only, in an ACTIVE group, and not while a
  /// leave or another removal is under way (`docs/protocols/groups.md`, "Leaving and removal").
  public var canRemoveMembers: Bool {
    isGroup && actingConversation?.status == .active && isGroupCreator && !isLeavingGroup
      && !isRemovingMember
  }

  /// Renaming is offered to the group's admin only, in an ACTIVE group (`group-info`).
  public var canRenameGroup: Bool {
    isGroup && actingConversation?.status == .active && isGroupCreator && !isLeavingGroup
  }

  /// Our own DID inside this conversation. For a group that is our per-group DID, which is what
  /// `Message.senderId` carries for messages we sent.
  public var currentUserDid: String? {
    conversation?.participants.first { $0.isCurrentUser }?.userId
  }

  /// The members of the group, ourselves included.
  ///
  /// The member table is the fresher source; the conversation participant list is the fallback
  /// for a group whose member broadcast has not arrived yet. Only a row of the member table can be
  /// removed: the repository removes current members only.
  public var members: [GroupMemberUi] {
    guard isGroup else { return [] }
    if !groupMembers.isEmpty {
      let ownDid = currentUserDid
      let canRemove = canRemoveMembers
      return groupMembers.map { member in
        let isSelf = ownDid.map { KotlinText.equals(member.groupDid, $0) } ?? false
        return GroupMemberUi(
          groupDid: member.groupDid, name: isSelf ? member.name : member.shownName, isSelf: isSelf,
          canRemove: canRemove && !isSelf, picture: isSelf ? ownPicture : member.picture,
          avatarSeed: isSelf ? AvatarGradient.ownSeed : member.avatarSeed)
      }
    }
    return (conversation?.participants ?? []).map { participant in
      GroupMemberUi(
        groupDid: participant.userId,
        name: conversation?.nicknameOf(participant.userId) ?? participant.displayName,
        isSelf: participant.isCurrentUser, picture: participant.isCurrentUser ? ownPicture : nil)
    }
  }

  public var memberCount: Int { members.count }

  /// The `@` the field ends in and what follows it, while the group takes a message.
  var mentionTrigger: (start: Int, query: String)? {
    isGroup && canSendMessage
      ? MentionDraft.trigger(in: messageInput, mentions: mentionDrafts) : nil
  }

  /// The members the list offers under the composer: those that the query after the last `@`
  /// picks out.
  public var mentionSuggestions: [GroupMember] {
    guard let trigger = mentionTrigger else { return [] }
    return MentionDraft.suggestions(groupMembers, ownDid: currentUserDid, query: trigger.query)
  }

  /// The group DIDs a mention may name when it is drawn: the members the group lists, those who
  /// left included, ourselves among them.
  var mentionableDids: Set<CodeUnitKey> {
    Set((groupMembers + groupSenders).map { CodeUnitKey($0.groupDid) })
  }

  /// The name the header shows: the group name for groups, the organisation for whistles, the
  /// other person otherwise. Nil while nothing names the conversation, so the screen shows its
  /// localized fallback.
  public var headerTitle: String? {
    switch conversation?.type {
    case .group: return conversation?.displayName
    case .whistle: return whistleOrganizationName
    default: return otherParticipant
    }
  }

  /// The organisation behind a whistle, as its row names it.
  ///
  /// Read from the row directly rather than through `Conversation.displayName`, whose last resort
  /// is an untranslated "Unknown". The row name comes first because it is the directory's own name
  /// for the organisation; the organisation participant carries the same name and stays named
  /// after accept rebinds it to the thread DID.
  private var whistleOrganizationName: String? {
    if let name = conversation?.name, !KotlinText.isBlank(name) { return name }
    guard
      let name = conversation?.participants.first(where: { !$0.isCurrentUser })?.displayName,
      !KotlinText.isBlank(name)
    else { return nil }
    return name
  }

  /// The logo of the organisation behind a whistle; nil for every other conversation type.
  public var headerLogoUrl: String? { isWhistle ? conversation?.avatarUrl : nil }

  /// The picture the other person, or the group's creator, set; nil when there is none.
  public var headerPicture: AttachmentImageRef? { conversation?.pictureRef }

  public var isMuted: Bool { conversation?.isMuted == true }

  /// Resolves a message sender to a display name.
  ///
  /// The nickname the user gave the person wins. Else it goes through the member table (members who
  /// left included, so their old messages keep the name), then the conversation participants, then a
  /// short tail of the sender DID: enough to tell two unnamed senders apart without inventing a
  /// name. Returns nil when there is nothing at all to show.
  public func senderNameFor(_ senderId: String) -> String? {
    if KotlinText.isBlank(senderId) { return nil }
    if let nickname = conversation?.nicknameOf(senderId) { return nickname }
    let member =
      groupMembers.first { KotlinText.equals($0.groupDid, senderId) }
      ?? groupSenders.first { KotlinText.equals($0.groupDid, senderId) }
    if let member {
      return KotlinText.isBlank(member.name) ? Self.didTail(senderId) : member.name
    }
    if let participant = conversation?.participants.first(where: {
      KotlinText.equals($0.userId, senderId)
    }) {
      return KotlinText.isBlank(participant.displayName)
        ? Self.didTail(senderId) : participant.displayName
    }
    return Self.didTail(senderId)
  }

  /// How many UTF-16 units of a DID name an unnamed sender: `DID_TAIL_LENGTH`.
  static let didTailLength = 6

  /// The last few characters of a DID, as a last-resort label for an unnamed sender: Kotlin's
  /// `"…" + takeLast(6)`, by UTF-16 code units.
  static func didTail(_ did: String) -> String {
    "\u{2026}" + String(decoding: did.utf16.suffix(didTailLength), as: UTF16.self)
  }
}
