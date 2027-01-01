import Foundation
import NyxCallProtocol
import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol

/// One rendered row of the chat list.
///
/// The list is flattened ahead of rendering rather than emitted from nested loops, because
/// scroll-to-message needs a message id to resolve to exactly one row of the list.
enum ChatRow: Sendable, Hashable, Identifiable {
  case message(MessageRow)
  case date(DateRow)
  case system(SystemRow)
  /// The line above the first message that was unread when the chat opened, with how many were.
  case unreadDivider(count: Int)
  /// A call with this contact, drawn among the messages by its start time.
  case call(CallRow)
  /// The notice that the chat is end-to-end encrypted: the first item of the list, above the oldest
  /// message. It is not a message and is never stored. iOS's.
  case encryptionNotice

  /// The key of `encryptionNotice`.
  static let encryptionNoticeKey = "encryption_notice"

  /// The key of `unreadDivider`.
  static let unreadDividerKey = "unread_divider"

  /// The row's stable key in the list.
  var key: String {
    switch self {
    case .encryptionNotice: Self.encryptionNoticeKey
    case .message(let row): row.key
    case .date(let row): row.key
    case .system(let row): row.key
    case .unreadDivider: Self.unreadDividerKey
    case .call(let row): row.key
    }
  }

  var id: String { key }

  /// A message bubble, holding the fields it draws rather than the domain `Message`.
  struct MessageRow: Sendable, Hashable {
    var id: String
    var senderId: String
    /// The message text, or the caption of an attachment message, which may be blank.
    var content: String
    /// Already formatted for display, so the work happens once per list rebuild rather than once
    /// per row evaluation.
    var time: String
    var status: MessageStatus
    /// True when we sent this message, which puts it on the end edge in the accent bubble.
    var isOwn: Bool
    /// The message's time, which decides whether it still belongs to the run above it.
    var timestamp: Int64
    /// True when no message of the same run sits directly above this one.
    var startsRun: Bool
    /// True when no message of the same run sits directly below this one.
    var endsRun: Bool
    /// The message's attachment items as the bubble draws them (`docs/protocols/attachments.md`,
    /// "On the device"), or nil for a text message.
    var media: MediaSummary?
    /// What this message replies to, or nil for a message that is not a reply.
    var quote: QuoteUi?
    /// The link preview under the text, or nil; in a whistle thread only a domain card.
    var preview: LinkPreviewUi?
    /// The message carries a disappearing-messages lifetime, which the time line marks with a timer
    /// icon.
    var timed: Int?
    /// The placeholder a view-once photo or video is drawn as, or nil for any other message. Such
    /// a row has no `media`: nothing of the item is drawn in the list.
    var viewOnce: ViewOnceUi?
    /// When the message is to be sent, while it waits on this device; nil for a message that is not
    /// scheduled. The bubble says so in place of its time and opens the scheduled message's menu.
    var scheduledAt: Int64?
    /// The reminder on this note, drawn under its bubble.
    var reminder: NoteReminder?
    /// The author replaced the text after sending it, which the time line marks with "Edited".
    var edited: Bool
    /// The mentions of `content` that name a member of the group, in text order.
    var mentions: [Mention]

    init(
      id: String,
      senderId: String,
      content: String,
      time: String,
      status: MessageStatus,
      isOwn: Bool,
      timestamp: Int64 = 0,
      startsRun: Bool = true,
      endsRun: Bool = true,
      media: MediaSummary? = nil,
      quote: QuoteUi? = nil,
      preview: LinkPreviewUi? = nil,
      timed: Int? = nil,
      viewOnce: ViewOnceUi? = nil,
      scheduledAt: Int64? = nil,
      reminder: NoteReminder? = nil,
      edited: Bool = false,
      mentions: [Mention] = []
    ) {
      self.id = id
      self.senderId = senderId
      self.content = content
      self.time = time
      self.status = status
      self.isOwn = isOwn
      self.timestamp = timestamp
      self.startsRun = startsRun
      self.endsRun = endsRun
      self.media = media
      self.quote = quote
      self.preview = preview
      self.timed = timed
      self.viewOnce = viewOnce
      self.scheduledAt = scheduledAt
      self.reminder = reminder
      self.edited = edited
      self.mentions = mentions
    }

    /// Prefixed: an inbound id is whatever the sender picked, and a bare id could spell the key of
    /// a row the list draws itself, which a lazy list does not allow twice.
    var key: String { "msg_\(id)" }
  }

  /// The separator above a day's rows. `date` is the label `DateSeparator` words, with the year
  /// when it is not this one; `timestamp` is a message time of that day, which the floating date at
  /// the top of the list is read from and the row's key is made of.
  struct DateRow: Sendable, Hashable {
    var date: String
    var timestamp: Int64
    /// The calendar day of `timestamp`, in the zone the rows were built in.
    var day: String

    init(date: String, timestamp: Int64, day: String? = nil) {
      self.date = date
      self.timestamp = timestamp
      self.day = day ?? dayKey(of: timestamp)
    }

    // The label has no year in it where it is the same, so the key is the day itself: two years of
    // one date do not share a row
    var key: String { "date_\(day)" }
  }

  /// A call the chat draws between messages: who placed it, how it ended and how long it talked.
  struct CallRow: Sendable, Hashable {
    var id: String
    var timestamp: Int64
    var media: Set<CallMedia>
    var direction: CallDirection
    /// nil for a group call that can be called neither answered nor missed yet, or ever.
    var outcome: CallOutcome?
    /// How long the call talked, nil when it was never answered.
    var durationMs: Int64?
    /// The group call the chat's strip offers: the row says so, and a tap joins it.
    var isLive = false

    var key: String { "call_\(id)" }
  }

  /// A line the chat draws between messages about the chat itself. `content` is what the message
  /// holds; `line` is the code it reads as, nil for plain text.
  struct SystemRow: Sendable, Hashable {
    var id: String
    var content: String
    /// What `content` decodes to, or nil when it is plain text.
    var line: SystemLine?
    /// Whether the change the line tells of came from us, which its sentence says as "you".
    var byOwn: Bool

    init(id: String, content: String, line: SystemLine? = nil, byOwn: Bool = false) {
      self.id = id
      self.content = content
      self.line = line
      self.byOwn = byOwn
    }

    var key: String { "system_\(id)" }
  }
}

/// Where a view-once photo or video stands for the one looking at the chat.
enum ViewOnceStage: Sendable, Hashable {
  /// Received and not opened yet: a tap opens the viewer.
  case toOpen
  /// Received and opened: the item is deleted and the row stays as a note of it.
  case opened
  /// Sent by us: the sender is never told whether it was opened.
  case sent
}

/// The placeholder of a view-once message: `stage` is where the message stands, `attachmentId` the
/// item a tap opens, for `ViewOnceStage.toOpen`, and nil otherwise.
struct ViewOnceUi: Sendable, Hashable {
  var stage: ViewOnceStage
  var attachmentId: String?
}

/// The placeholder `message` is drawn as when it is view-once; nil for any other message. A
/// received item counts as opened once the viewer stamped it or its item was deleted.
func viewOnceOf(_ message: Message, isOwn: Bool) -> ViewOnceUi? {
  if !message.viewOnce { return nil }
  if isOwn { return ViewOnceUi(stage: .sent, attachmentId: nil) }
  guard let item = message.attachments.first, message.viewedAt == nil else {
    return ViewOnceUi(stage: .opened, attachmentId: nil)
  }
  return ViewOnceUi(stage: .toOpen, attachmentId: item.id)
}

/// The calendar day of `timestamp` in the device's zone, as a sortable key: what the messages under
/// one separator share.
func dayKey(of timestamp: Int64, timeZone: TimeZone = .current) -> String {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = timeZone
  let parts = calendar.dateComponents(
    [.year, .month, .day], from: Date(timeIntervalSince1970: Double(timestamp) / 1_000))
  return String(
    format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
}

/// The quote block of a reply, as the bubble draws it.
struct QuoteUi: Sendable, Hashable {
  /// The id of the original, which a tap jumps to.
  var targetId: String
  /// Who sent the original, as a DID the screen turns into a name; blank when nothing is known of
  /// it.
  var senderId: String
  /// The original is ours, which the block names "You".
  var isOwn: Bool
  /// What the original was.
  var kind: ReplyKind
  /// The original's text or caption, cut for the block; nil for media without one.
  var text: String?
  /// The original is stored on this device, so a tap has somewhere to scroll to. When it is not,
  /// the quote still shows what the sender's snippet said.
  var available: Bool

  /// Nothing to show of the original: no snippet, and no media kind to name.
  var isUnavailable: Bool { text == nil && kind == .text }
}

/// The link preview card of a message, as the bubble draws it: nyx-android's `LinkPreviewUi`. The
/// thumbnail is not here: the card asks the image loader for it by the message id
/// (`AttachmentImageRef.linkPreview(messageId:)`), so the bytes never ride through the list.
struct LinkPreviewUi: Sendable, Hashable, CustomStringConvertible {
  /// The page, as the sender's text has it; a tap on the card opens it.
  var url: String
  var title: String
  var pageDescription: String?
  /// The site, derived from `url` as written, never sent by the peer.
  var host: String
  /// The message has a thumbnail to ask for.
  var hasThumb: Bool
  /// The card of a whistle thread: only `host`, built from the text, nothing fetched.
  var domainOnly = false

  // Fixed text only: the page's words are what this app keeps out of logs
  var description: String { "LinkPreviewUi(hasThumb=\(hasThumb))" }
}

/// The card of `message`'s link preview; nil when it has none. In a whistle thread a stored preview
/// is never read: the card is the domain of the first link in the text, built locally.
func previewOf(_ message: Message, isWhistle: Bool) -> LinkPreviewUi? {
  if isWhistle {
    guard let link = LinkDetector.links(message.content).first else { return nil }
    return LinkPreviewUi(
      url: link.url, title: "", pageDescription: nil, host: LinkDetector.hostOf(link.url),
      hasThumb: false, domainOnly: true)
  }
  guard let preview = message.linkPreview else { return nil }
  return LinkPreviewUi(
    url: preview.url, title: preview.title, pageDescription: preview.pageDescription,
    host: LinkDetector.hostOf(preview.url), hasThumb: preview.hasThumb)
}

/// What a message is quoted as: its first attachment's kind, text for a message with none: nyx-android's
/// `replyKindOf`. The wire has no video kind, so a video reads as a file.
func replyKindOf(_ message: Message) -> ReplyKind {
  switch message.attachments.first?.kind {
  case nil: .text
  case .image: .image
  case .voice: .voice
  case .video, .file: .file
  }
}

/// The quote of `reply`: the stored original when `byRef` has it, so a quote shows the message as
/// it is here, and otherwise the snippet the sender put on the wire. A quote names its original by
/// sender and id, since two senders may hold the same id, so a quote with no sender names nothing
/// and is never available. An original that is stored but older than the window (`olderQuoted`,
/// its local id by reference) shows the snippet too, and can be tapped.
func quoteOf(
  _ reply: ReplyTo,
  byRef: [MessageRef: Message],
  currentUserDid: String?,
  olderQuoted: [MessageRef: String] = [:]
) -> QuoteUi {
  let ref = MessageRef(senderId: reply.senderId, wireId: reply.id)
  let named = !KotlinText.isBlank(reply.senderId)
  guard let original = named ? byRef[ref] : nil else {
    let older = named ? olderQuoted[ref] : nil
    return QuoteUi(
      targetId: older ?? reply.id,
      senderId: reply.senderId,
      isOwn: isOwnMessage(senderId: reply.senderId, currentUserDid: currentUserDid),
      kind: reply.kind,
      text: reply.text,
      available: older != nil)
  }
  if original.isDeleted {
    return QuoteUi(
      targetId: reply.id,
      senderId: reply.senderId,
      isOwn: isOwnMessage(senderId: reply.senderId, currentUserDid: currentUserDid),
      kind: .text,
      text: nil,
      available: false)
  }
  return QuoteUi(
    targetId: original.id,
    senderId: original.senderId,
    isOwn: isOwnMessage(senderId: original.senderId, currentUserDid: currentUserDid),
    kind: replyKindOf(original),
    text: MessageText.hasText(original.content)
      ? ReplyToCodec.snippetOf(original.content) : nil,
    available: true)
}

/// Who a quote names: "You" for our own message, else the sender's name, else the unknown label.
func quoteAuthorOf(_ quote: QuoteUi, state: ChatUiState) -> String {
  quote.isOwn
    ? L10n.string(.chatReplyToYou)
    : state.senderNameFor(quote.senderId) ?? L10n.string(.chatUnknownUser)
}

/// Who the reply bar names, as `quoteAuthorOf(_:state:)` names a quote's author.
func replyAuthorOf(_ reply: ReplyTo, state: ChatUiState) -> String {
  isOwnMessage(senderId: reply.senderId, currentUserDid: state.currentUserDid)
    ? L10n.string(.chatReplyToYou)
    : state.senderNameFor(reply.senderId) ?? L10n.string(.chatUnknownUser)
}

/// Flattens messages into the row order of the bottom-anchored list: nyx-android's
/// `buildChatRows`.
///
/// Index 0 is the bottom of the screen, so the list runs newest first: for each date group the
/// messages come first (newest to oldest) and the separator after them, which puts the separator
/// above its group once the list is drawn bottom up. System lines sit among the messages in time
/// order, so each day holds both; the encryption notice goes last and ends up pinned at the very
/// top.
///
/// - Parameters:
///   - messages: the conversation's messages, oldest first.
///   - currentUserDid: our own DID *in this conversation*, a per-conversation pairwise DID, and
///     the only thing `Message.senderId` can be compared against. Nil while the conversation is
///     still loading, in which case nothing is attributed to us rather than everything.
///   - sendFailures: why each attachment message of this process failed for good, by message id
///     (`docs/protocols/attachments.md`), for the line under a failed bubble.
///   - canExport: whether the conversation lets items out of the app: a direct
///     or group conversation that has loaded, never a whistle thread.
///   - isWhistle: whether the conversation is a whistle thread, whose organisation images take one
///     fixed tile shape and whose own items say what the gateway reported.
///   - olderQuoted: quoted originals that are stored but older than `messages`, by reference to
///     their local ids, whose quotes can be tapped.
///   - showsEncryptionNotice: whether the list starts with the notice that the chat is end-to-end
///     encrypted: once the oldest message of the conversation is in the window, and for an empty
///     conversation, so that it is the first thing in every chat, whatever its kind.
///   - unreadAnchor: the first message that was unread when the chat opened, which the "new
///     messages" line is drawn above; nil draws none.
///   - now: the moment "today" and "yesterday" are told from.
///   - mentionableDids: the group DIDs of the members the group lists, those who left included;
///     a mention of any other DID is drawn as plain text.
///   - hidingExpiredAt: when the rows are built (epoch millis); a message whose lifetime ended by
///     then is left out, so a row that is due does not show while the sweep that deletes it is
///     still to run. Nil leaves every message in.
func buildChatRows(
  messages: [Message],
  currentUserDid: String?,
  sendFailures: [String: AttachmentSendFailure] = [:],
  canExport: Bool = false,
  isWhistle: Bool = false,
  olderQuoted: [MessageRef: String] = [:],
  showsEncryptionNotice: Bool = false,
  unreadAnchor: UnreadAnchor? = nil,
  now: Date = Date(),
  mentionableDids: Set<CodeUnitKey> = [],
  hidingExpiredAt: Int64? = nil,
  calls: [CallLogEntry] = [],
  groupCalls: [GroupCall] = [],
  liveCallID: String? = nil,
  hasOlderMessages: Bool = false
) -> [ChatRow] {
  // A SYSTEM message that holds a code this build does not know is left out, not shown as its JSON
  let drawn = messages.filter { message in
    (message.type != .system || isPlainSystemText(message.content)
      || SystemLineCodec.decode(message.content) != nil)
      && (hidingExpiredAt == nil || message.expiresAt.map { $0 > (hidingExpiredAt ?? 0) } ?? true)
  }
  let regularMessages = drawn.filter { $0.type != .system }
  // Built only when some message is a reply, so a chat without any pays nothing for it. A deleted
  // original stays in it, so its quote reads as a missing one
  var byRef: [MessageRef: Message] = [:]
  if regularMessages.contains(where: { $0.replyTo != nil }) {
    for message in regularMessages { byRef[message.ref] = message }
  }
  let shown = drawn.filter { !$0.isDeleted }

  // Kotlin's groupBy, on the calendar day: the groups in the order their first message comes,
  // newest first. System lines sit among the messages in time order, so each day holds both.
  // Calls sit among the messages by their start time: one newest-first list of both.
  enum Entry {
    case message(Message)
    case call(ChatRow.CallRow)

    var timestamp: Int64 {
      switch self {
      case .message(let message): message.timestamp
      case .call(let call): call.timestamp
      }
    }
  }
  var callRows =
    calls.map(ChatRow.CallRow.init(log:))
    + groupCalls.map { call in
      ChatRow.CallRow(
        call, isLive: liveCallID.map { $0.utf8.elementsEqual(call.callId.utf8) } ?? false)
    }
  // A call older than every message held belongs to a page that is not loaded yet
  if hasOlderMessages, let oldest = messages.map(\.timestamp).min() {
    callRows.removeAll { $0.timestamp < oldest }
  }
  var timeline: [Entry] = []
  var newestCalls = callRows.sorted { $0.timestamp > $1.timestamp }[...]
  for message in shown.reversed() {
    while let call = newestCalls.first, call.timestamp >= message.timestamp {
      timeline.append(.call(call))
      newestCalls = newestCalls.dropFirst()
    }
    timeline.append(.message(message))
  }
  timeline.append(contentsOf: newestCalls.map(Entry.call))

  var days: [String] = []
  var entriesByDay: [String: [Entry]] = [:]
  for entry in timeline {
    let day = dayKey(of: entry.timestamp)
    if entriesByDay[day] == nil { days.append(day) }
    entriesByDay[day, default: []].append(entry)
  }

  var rows: [ChatRow] = []
  for day in days {
    let entriesForDate = entriesByDay[day] ?? []
    for entry in entriesForDate {
      let message: Message
      switch entry {
      case .call(let call):
        rows.append(.call(call))
        continue
      case .message(let found):
        message = found
      }
      if message.type == .system {
        rows.append(.system(systemRowOf(message, currentUserDid: currentUserDid)))
        continue
      }
      let isOwn = isOwnMessage(senderId: message.senderId, currentUserDid: currentUserDid)
      rows.append(
        .message(
          ChatRow.MessageRow(
            id: message.id,
            senderId: message.senderId,
            content: message.content,
            time: formatMessageTime(message.timestamp),
            status: message.status,
            isOwn: isOwn,
            timestamp: message.timestamp,
            // A view-once message draws its placeholder and nothing of the item
            media: message.viewOnce
              ? nil
              : mediaSummary(
                message, isOwn: isOwn, failure: sendFailures[message.id], canExport: canExport,
                isWhistle: isWhistle),
            quote: message.replyTo.map {
              quoteOf(
                $0, byRef: byRef, currentUserDid: currentUserDid, olderQuoted: olderQuoted)
            },
            preview: previewOf(message, isWhistle: isWhistle),
            timed: isWhistle ? nil : message.ttlSecs,
            viewOnce: viewOnceOf(message, isOwn: isOwn),
            scheduledAt: message.status == .scheduled ? message.scheduledAt : nil,
            reminder: message.reminder,
            edited: message.editedAt != nil,
            mentions: MentionsCodec.validated(message.mentions, text: message.content)
              .filter { mentionableDids.contains(CodeUnitKey($0.did)) }
          )))
      if message.id == unreadAnchor?.firstMessageId, let count = unreadAnchor?.count {
        rows.append(.unreadDivider(count: count))
      }
    }
    let first = entriesForDate[0].timestamp
    rows.append(
      .date(
        ChatRow.DateRow(
          date: formatMessageDate(first, now: now), timestamp: first, day: day)))
  }

  rows = withRuns(rows)
  // Last, so that it is the top of the list drawn bottom up
  if showsEncryptionNotice { rows.append(.encryptionNotice) }
  return rows
}

extension ChatRow.CallRow {
  /// A 1:1 call of the log.
  init(log call: CallLogEntry) {
    self.init(
      id: call.callID, timestamp: call.createdAt, media: call.media, direction: call.direction,
      outcome: call.outcome,
      durationMs: call.connectedAt.flatMap { start in call.endedAt.map { max(0, $0 - start) } })
  }

  /// A group's call, by Android's rules: answered when this device got into it and missed
  /// otherwise, with the length from its last join. Neither is said of a member's call that is
  /// still open, where the strip has not answered or does not offer it, of one of ours this device
  /// was never in, which was started on another that alone knows whether anyone answered, or of one
  /// whose row is older than the record of the join.
  init(_ call: GroupCall, isLive: Bool) {
    let notKept = call.joinedAt == GroupCall.joinNotKept
    let joinedAt = notKept ? nil : call.joinedAt
    let outcome: CallOutcome? =
      if isLive {
        .inProgress
      } else if joinedAt != nil || (notKept && call.own) {
        .answered
      } else if notKept || call.endedAt == nil || call.own {
        nil
      } else {
        .missed
      }
    // An end later than the room lives is when the call was swept, not how long it talked
    let endedAt = call.endedAt.flatMap {
      $0 - call.startedAt <= GroupCallLimits.roomLifetimeMs ? $0 : nil
    }
    self.init(
      id: call.callId, timestamp: call.startedAt, media: call.video ? [.audio, .video] : [.audio],
      direction: call.own ? .outgoing : .incoming, outcome: outcome,
      durationMs: outcome == .answered
        ? joinedAt.flatMap { joined in endedAt.map { max(0, $0 - joined) } } : nil,
      isLive: isLive)
  }
}

/// One entry of the sequence runs are cut from: a message, or anything else that ends a run.
enum RunEntry: Equatable {
  case message(senderId: String, timestamp: Int64)
  case divider
}

/// Where a message sits in its run.
struct RunPosition: Equatable {
  var startsRun: Bool
  var endsRun: Bool
}

/// The longest gap between two messages of one run.
let runMaxGapMillis: Int64 = 3 * 60 * 1_000

/// Where each of `entries`, oldest first, sits in its run: consecutive messages from one sender, no
/// divider between them, each no more than `runMaxGapMillis` after the previous one.
func runPositions(_ entries: [RunEntry]) -> [RunPosition] {
  func joined(_ earlier: RunEntry, _ later: RunEntry) -> Bool {
    guard case .message(let earlierSender, let earlierTime) = earlier,
      case .message(let laterSender, let laterTime) = later
    else { return false }
    return KotlinText.equals(earlierSender, laterSender)
      && abs(laterTime - earlierTime) <= runMaxGapMillis
  }
  return entries.indices.map { index in
    RunPosition(
      startsRun: index == 0 || !joined(entries[index - 1], entries[index]),
      endsRun: index == entries.count - 1 || !joined(entries[index], entries[index + 1]))
  }
}

/// `rows`, newest first, with the run position of each message row set.
private func withRuns(_ rows: [ChatRow]) -> [ChatRow] {
  let oldestFirst = Array(rows.reversed())
  let positions = runPositions(
    oldestFirst.map { row in
      if case .message(let message) = row {
        return .message(senderId: message.senderId, timestamp: message.timestamp)
      }
      return .divider
    })
  return zip(oldestFirst, positions).reversed().map { row, position in
    guard case .message(var message) = row else { return row }
    message.startsRun = position.startsRun
    message.endsRun = position.endsRun
    return .message(message)
  }
}

/// Whether a `SYSTEM` message's content is text rather than a code (`SystemLineCodec`).
private func isPlainSystemText(_ content: String) -> Bool { !content.hasPrefix("{") }

private func systemRowOf(_ message: Message, currentUserDid: String?) -> ChatRow.SystemRow {
  let line = SystemLineCodec.decode(message.content)
  var byOwn = false
  // A new admin's line is "you" when the member it is about is us: it names nobody who did it
  if case .memberChanged(.admin, let memberDid, _) = line {
    byOwn = isOwnMessage(senderId: memberDid, currentUserDid: currentUserDid)
  } else if let byDid = line?.byDid {
    byOwn = isOwnMessage(senderId: byDid, currentUserDid: currentUserDid)
  }
  return ChatRow.SystemRow(id: message.id, content: message.content, line: line, byOwn: byOwn)
}

/// The items of an attachment message as its bubble draws them; nil for a text message.
///
/// - Parameters:
///   - failure: why the message failed to send, when the transfer layer knows; carried only while
///     the message is `FAILED`, since a resend that is under way has nothing to explain yet.
///   - canExport: whether the conversation lets items out of the app.
///   - isWhistle: whether the message is in a whistle thread.
func mediaSummary(
  _ message: Message,
  isOwn: Bool,
  failure: AttachmentSendFailure? = nil,
  canExport: Bool = false,
  isWhistle: Bool = false
) -> MediaSummary? {
  if message.attachments.isEmpty { return nil }
  return MediaSummary(
    items: message.attachments.map {
      $0.toAttachmentUi(
        messageId: message.id, isOwn: isOwn, messageStatus: message.status, canExport: canExport,
        isWhistle: isWhistle)
    },
    failure: message.status == .failed ? failure : nil
  )
}

/// The ids of the message rows in `rows`.
func messageIdsOf(_ rows: [ChatRow]) -> Set<String> {
  var ids: Set<String> = []
  for row in rows {
    if case .message(let message) = row { ids.insert(message.id) }
  }
  return ids
}

/// How many message rows from others in `rows` were not in `known`, the ids on screen at the last
/// look: nyx-android's `countArrivals`. A nil `known` means the list has not been seen yet, so
/// everything in it is history.
///
/// Arrivals are counted by id rather than by the newest row changing: a message that waited in the
/// mediator's queue is stamped with when it was sent and can land in the middle of the list,
/// leaving the newest row as it was.
///
/// Only a row below the first visible one (`firstVisibleIndex`, row 0 being the bottom) counts: an
/// arrival the user can already see, or one that landed above the screen in older history, is not
/// something a jump-to-latest control needs to point at.
func countArrivals(_ rows: [ChatRow], known: Set<String>?, firstVisibleIndex: Int = .max) -> Int {
  guard let known else { return 0 }
  return rows.enumerated().count { index, row in
    guard case .message(let message) = row else { return false }
    return !message.isOwn && !known.contains(message.id) && index < firstVisibleIndex
  }
}

/// Whether a received bubble draws its sender's name: the first bubble of a run in a group, where
/// the side of the screen does not say who spoke.
func showsSenderName(isGroup: Bool, startsRun: Bool) -> Bool { isGroup && startsRun }
