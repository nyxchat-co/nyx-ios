/// The DIDComm `type` of every message the app exchanges with a peer: a contact, a group member or
/// an organisation's gateway.
///
/// nyx-android's `DidCommTypes` holds the same URIs for the types two or more of its classes build
/// or match; the rest it keeps in their codec. The mediator's own types (`auth`, `ack`, `nack`,
/// `push-register`, the `blob-*` frames) belong to the transport and are not here.
public enum DIDCommType: String, Sendable, CaseIterable {
  /// A chat text, whose body is the text itself as a JSON string (`docs/protocols/whistles.md`,
  /// "Messages, receipts and the ratchet"). nyx-android: `DidCommTypes.CHAT_MESSAGE`.
  case basicMessage = "https://example.org/protocols/basic/1.0/message"

  /// The 1:1 invitation the scanner of a QR code sends (`InviteBody`).
  /// nyx-android: `DidCommTypes.INVITE`.
  case invite = "https://didcomm.org/navia/1.0/invite"
  /// The answer to an `invite` (`InviteBody`).
  /// nyx-android: `DidCommTypes.INVITE_ACCEPT`.
  case inviteAccept = "https://didcomm.org/navia/1.0/invite-accept"

  /// nyx-android: `DidCommTypes.GROUP_INVITE` (`GroupInviteBody`).
  case groupInvite = "https://didcomm.org/navia/1.0/group-invite"
  /// nyx-android: `DidCommTypes.GROUP_INVITE_ACCEPT` (`GroupInviteAcceptBody`).
  case groupInviteAccept = "https://didcomm.org/navia/1.0/group-invite-accept"
  /// nyx-android: `DidCommTypes.GROUP_MEMBERS` (`GroupMembersBody`).
  case groupMembers = "https://didcomm.org/navia/1.0/group-members"
  /// nyx-android: `DidCommTypes.GROUP_LEAVE` (`GroupLeaveBody`).
  case groupLeave = "https://didcomm.org/navia/1.0/group-leave"
  /// nyx-android: `DidCommTypes.GROUP_REMOVE` (`GroupRemoveBody`).
  case groupRemove = "https://didcomm.org/navia/1.0/group-remove"
  /// nyx-android: `DidCommTypes.GROUP_REFUSED`. An inviter who is not the group's creator says
  /// that it did not take the accepter in (`{"group_id"}`, `GroupLeaveBody`). A 1.0.x app does not
  /// know the type and drops it.
  case groupRefused = "https://didcomm.org/navia/1.0/group-refused"

  /// Source to the organisation's opener DID (`docs/protocols/whistles.md`, "Handshake messages",
  /// `WhistleOpenBody`).
  case whistleOpen = "https://didcomm.org/navia-whistle/2.0/open"
  /// Organisation opener DID to the source; the body names the thread DID (the protocol,
  /// `WhistleAcceptBody`).
  case whistleAccept = "https://didcomm.org/navia-whistle/2.0/accept"
  /// Organisation opener DID to the source: no thread DID was free for the open, which is kept and
  /// answered by an accept later; the body says when to try again.
  case whistleBusy = "https://didcomm.org/navia-whistle/2.0/busy"
  /// Either direction, from a thread DID or the opener DID.
  case whistleClose = "https://didcomm.org/navia-whistle/1.0/close"
  /// Source to the organisation's opener DID: delete the thread of the sender (`WhistleEraseCodec`).
  /// Bare, with an empty body. nyx-android: `DidCommTypes.WHISTLE_ERASE`.
  case whistleErase = "https://didcomm.org/navia-whistle/1.0/erase"
  /// The organisation moves a thread to a new thread DID. Only ever the inner message of
  /// the thread's ratchet session: it is never in `RatchetWire.bareTypes`.
  case whistleThreadRebind = "https://didcomm.org/navia-whistle/2.0/thread-rebind"

  /// The receipt of persisted messages (`docs/protocols/whistles.md`, "Messages, receipts and the
  /// ratchet", `DeliveredBody`).
  case delivered = "https://didcomm.org/navia/1.0/delivered"
  /// The attachment descriptor (`docs/protocols/attachments.md`, "Descriptor:
  /// `navia-media/1.0/attachment`", `AttachmentDescriptorCodec`).
  case attachment = "https://didcomm.org/navia-media/1.0/attachment"
  /// A whistle gateway's report on fetching the items of a descriptor.
  case fetchStatus = "https://didcomm.org/navia-media/1.0/fetch-status"

  /// A member of a direct or group chat sets its disappearing-messages setting
  /// (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet", `ChatTimerCodec`).
  /// nyx-android: `ChatTimerCodec.TYPE_CHAT_TIMER`.
  case chatTimer = "https://didcomm.org/navia/1.0/chat-timer"
  /// A reaction to a message, or its removal (`ReactionCodec`). nyx-android:
  /// `ReactionCodec.TYPE_REACTION`.
  case reaction = "https://didcomm.org/navia/1.0/reaction"
  /// A message pinned in the chat, or unpinned (`PinBody`). nyx-android: `PinCodec.TYPE_PIN`.
  case pin = "https://didcomm.org/navia/1.0/pin"
  /// The author's edit of a message (`MessageEditCodec`). nyx-android:
  /// `MessageEditCodec.TYPE_MESSAGE_EDIT`.
  case messageEdit = "https://didcomm.org/navia/1.0/message-edit"
  /// The author's request to remove messages it sent (`MessageDeleteCodec`). nyx-android:
  /// `MessageDeleteCodec.TYPE_MESSAGE_DELETE`.
  case messageDelete = "https://didcomm.org/navia/1.0/message-delete"
  /// The author's request to the peer of a direct chat to delete the chat it holds with the sender
  /// (`ChatDeleteCodec`). Names no conversation. nyx-android: `ChatDeleteCodec.TYPE_CHAT_DELETE`.
  case chatDelete = "https://didcomm.org/navia/1.0/chat-delete"
  /// The proof that a scan of an invite code was of a code its sender still held
  /// (`ContactConfirmCodec`). nyx-android: `ContactConfirmCodec.TYPE_CONTACT_CONFIRM`.
  case contactConfirm = "https://didcomm.org/navia/1.0/contact-confirm"
  /// A peer's or a group member's new display name (`ProfileCodec`). nyx-android:
  /// `DidCommTypes.PROFILE`.
  case profile = "https://didcomm.org/navia/1.0/profile"
  /// The group creator's new group name (`ProfileCodec`). nyx-android: `DidCommTypes.GROUP_INFO`.
  case groupInfo = "https://didcomm.org/navia/1.0/group-info"
  /// A contact moves its side of a direct chat to a new mailbox DID, with the full bundle of that
  /// DID (`DidRebindBody`). Only ever the inner message of the pair's ratchet session: it is never
  /// in `RatchetWire.bareTypes`, and it is never hinted.
  case didRebind = "https://didcomm.org/navia/1.0/did-rebind"
  /// The signed list of a root's linked devices, with a spare bundle for each device it adds
  /// (`DevicesBody`). Quiet: it goes behind a frame the person wrote, never alone.
  case devices = "https://didcomm.org/navia/1.0/devices"
  /// A bundle one DID parks with another so the peer can start a session without a round trip
  /// (`SpareBundle`). Quiet like `devices`.
  case spare = "https://didcomm.org/navia/1.0/spare"
  /// The items two devices of one account keep each other's state with (`SyncBody`). Only ever the
  /// inner message of a link pair's ratchet session, advertised with `wake: []`, and never alone.
  case sync = "https://didcomm.org/navia/1.0/sync"
  /// The first frame the main device sends a device that showed a link code (`LinkBody`), and the
  /// answer of that device (`LinkAcceptBody`). Only ever the inner message of a link pair's
  /// ratchet session.
  case link = "https://didcomm.org/navia/1.0/link"
  case linkAccept = "https://didcomm.org/navia/1.0/link-accept"
  /// The main device's answer to a link code it refuses (`LinkRefusedBody`): the reason, nothing else.
  case linkRefused = "https://didcomm.org/navia/1.0/link-refused"
  /// The chat of a contact folded into an older chat with the same person (`ContactMergeBody`).
  /// nyx-android: `ContactMergeCodec.TYPE_CONTACT_MERGE`.
  case contactMerge = "https://didcomm.org/navia/1.0/contact-merge"

  /// A member opened a group call room (`GroupCallStartBody`): the call id, the secret that derives
  /// the room and its tokens, and the media. Sent over the group's ratchet sessions.
  case gcallStart = "https://didcomm.org/navia/1.0/gcall-start"
  /// The last participant left a group call, or its starter cancelled it (`GroupCallEndBody`).
  case gcallEnd = "https://didcomm.org/navia/1.0/gcall-end"
  /// The ring key of the sender's DID in a group (`GroupRingKeyBody`), which the members ring it
  /// with. Sent over the group's ratchet sessions, behind another frame.
  case gcallRingKey = "https://didcomm.org/navia/1.0/gcall-ring-key"
  /// The ring key of a linked device, for its own DID, body and rules as `gcallRingKey`. A type of
  /// its own, so it is never taken for the key of the member's phone.
  case gcallRingKeyDevice = "https://didcomm.org/navia/1.0/gcall-ring-key-device"
  /// The person turned a call down, or joined a group call, on another device of the account
  /// (`CallHandledBody`). Only ever the inner message of a `sync sent` item: from a peer it is
  /// dropped.
  case gcallHandled = "https://didcomm.org/navia/1.0/gcall-handled"
}
