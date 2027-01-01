import Foundation
import GRDB
import NyxDomain
import NyxFoundation

/// The schema of the app's database: the tables, columns, indices and foreign keys of nyx-android's
/// Room `AppDatabase` at its schema version 38 (`androidVersion`), which iOS keeps as its schema
/// version 45 (`version`, with the call dedupe set and the group calls of `callStatements`, the `mailboxes` table of
/// `mailboxStatements`, the device tables of `deviceStatements`, the diagnostic log of `diagStatements` and the wallet of `payStatements` in a shape of their own, `pay_codes`
/// being Room's, and the `group_member_moves` and `group_leave_delay` tables, which Room keeps as the `moved_to` column of
/// `group_members` and the `not_before` column of `group_leave_outbox`). The two numbers are
/// independent: `version` is only the `PRAGMA user_version` of this file, while `androidVersion`
/// is the number a backup manifest names, which each platform compares with its own (`BackupDatabase.appSchema`),
/// so it follows Room's `@Database(version)` and never `version`. Room 31 to 38 added `messages.from_sync`,
/// `diag_event`, `pending_unlinks`, `mailboxes.moves_to`, `group_ring_keys`, `contact_pictures`,
/// the `successor_did` of `group_leave_outbox`, `device_closings` and the `removal` of
/// `message_control_outbox`, which iOS has. Its own 31 aligned `pay_codes` with Room's key
/// (`kind`, `code`) and `mailboxes` with Room's columns (`replaces`, `old_close_at`, `confirmed_at`,
/// `last_traffic_at`, `renew_epoch`, `renew_not_before`), so a backup restores them on either
/// platform. 29 made `messages.repeat` NOT NULL
/// DEFAULT 'none' and moved `conversations.pair_secret` to Room's place, after 28 added `sent_at` to
/// `messages` and `message_recipients`, 26 the `wake_pad_seed` of `account`, 25 the `pair_secret` of
/// `conversations` and 24 the reminder of a note (`remind_at`, `repeat`): Room 28 to 30 added the same
/// columns, so all of them are Room's own now. 22 added the paced close time and the first sighting
/// of an orphan to a mailbox, 21 the socket of each pay mark and the renewal due time of a mailbox,
/// 20 the pay tables, 19 the mailboxes of the maximum anonymity mode; 13 the timed mute and the
/// archive, 14 the composer draft columns of `conversations`, 15 the `nickname` of `contacts`, 16
/// the `name_rev` of `account`, `conversations` and `group_members`, 17 `messages.mentions` and
/// `conversations.unread_mention`, 18 the pictures: `avatar_rev` of `account`, `avatar_rev`,
/// `has_avatar` and `share_avatar` of `conversations`, and the tables `account_avatar` and
/// `conversation_avatars`. Android's 18 is the squash that replaced `processed_messages` with the
/// inbound journal (`inbox_journal`) and added `pending_invitations`; its 19 is the squash that
/// made `messages.id` a key of this device and keyed a message by the sender it travelled under
/// and the id that sender gave it (`wire_sender_id`, `wire_id`); its 20 is the squash that added
/// the pairwise ratchet's tables (`ratchet_accounts`, `ratchet_sessions`, `ratchet_peers`) and the
/// inviter's keys on an incoming group invite (`incoming_group_invites.rk`); its 21 is the squash
/// that added the control frames' state: the chat timer and the scan verification on
/// `conversations`, the timer and view-once columns and the edit and delete marks on `messages`,
/// the invite's timer on `incoming_group_invites`, and the tables of reactions, parked control
/// frames, the control outbox and message tombstones. Its 22 added the hidden chats (the
/// `is_hidden` and `marked_unread` columns of `conversations` and the `hidden_code` table) and
/// the media screen's `conversation_id` and `message_timestamp` columns of `attachments`, with the
/// index that reads a conversation's items newest first; its 23 the scheduled send
/// (`messages.scheduled_at` and the index over `status` and `scheduled_at`); its 24 the `account`
/// table, which holds the display name, avatar and mediator DID; its 25 the delete on both sides
/// (the `chat_delete_outbox` table and the `erase` column of `group_leave_outbox`); its 26 the
/// `blocked` mark of `conversations`; its 27 the call tables and the pinned columns of `messages`, and the `nickname` of `contacts`.
///
/// Version 41 is the first public release's. A later schema change replaces `statements`, raises
/// `version` (`SchemaParityTests` fails until it does) and adds the `Migration` from the version
/// before to `migrations`, all in one step: `scripts/ci-hygiene.sh schema` fails until it does. A file no
/// step leads from is left as it is, and the person is asked to update (`apply(to:)`).
///
/// Each statement is the `createSql` of its table or index in
/// `app/schemas/com.nyx.nyxchat.data.local.database.AppDatabase/30.json`, with `${TABLE_NAME}`
/// filled in, as nyx-android's own migrations copy theirs: every column with its type (Room writes
/// each column's affinity as its type), `NOT NULL` and default, the primary key, the foreign keys
/// with their `ON UPDATE` and `ON DELETE` actions, and the indices and unique indices under Room's
/// names. `SchemaParityTests` reads Room's own export (`Tests/Fixtures/room_38.json` in NyxCore)
/// and compares it with the statements and with what SQLite reports of a database they created.
///
/// Room's `room_master_table`, which holds its identity hash, is not created: the file's
/// `PRAGMA user_version` holds `version`, as Room keeps its own there.
enum AppDatabaseSchema {
  /// The schema version of this build, stored in the file's `PRAGMA user_version`.
  static let version = 45

  /// The Room schema version `statements` mirror: `AppDatabase`'s `@Database(version = 38)`.
  /// It rises with Android's: an archive of a newer schema is refused, so a number left behind stops
  /// every restore and transfer from an Android phone.
  static let androidVersion = 38

  /// The `CREATE TABLE` and `CREATE INDEX` statements, in the order Room creates them: each table
  /// of `entities` in turn, followed by its indices.
  static let statements: [String] = [
    // messages
    """
    CREATE TABLE IF NOT EXISTS `messages` (`id` TEXT NOT NULL, `wire_id` TEXT NOT NULL, \
    `conversation_id` TEXT NOT NULL, `sender_id` TEXT NOT NULL, `content` TEXT NOT NULL, \
    `timestamp` INTEGER NOT NULL, `status` TEXT NOT NULL, `type` TEXT NOT NULL, \
    `attachment_references` TEXT, `reply_to_message_id` TEXT, `reply_quote` TEXT, `link_preview` \
    TEXT, `mentions` TEXT, `wire_sender_id` TEXT NOT NULL, `ttl_secs` INTEGER, `expires_at` INTEGER, `view_once` \
    INTEGER NOT NULL DEFAULT 0, `viewed_at` INTEGER, `edited_at` INTEGER, `deleted_at` INTEGER, \
    `scheduled_at` INTEGER, `pinned_at` INTEGER, `pinned_until` INTEGER, `pinned_by` TEXT, \
    `remind_at` INTEGER, `repeat` TEXT NOT NULL DEFAULT 'none', `sent_at` INTEGER, `from_sync` INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(`id`), FOREIGN KEY(`conversation_id`) REFERENCES `conversations`(`id`) ON UPDATE \
    NO ACTION ON DELETE CASCADE )
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_messages_conversation_id` ON `messages` (`conversation_id`)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_messages_conversation_id_timestamp_id` ON `messages` \
    (`conversation_id`, `timestamp`, `id`)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_messages_timestamp` ON `messages` (`timestamp`)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_messages_sender_id` ON `messages` (`sender_id`)
    """,
    """
    CREATE UNIQUE INDEX IF NOT EXISTS `index_messages_wire_sender_id_wire_id` ON `messages` \
    (`wire_sender_id`, `wire_id`)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_messages_status` ON `messages` (`status`)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_messages_expires_at` ON `messages` (`expires_at`)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_messages_status_scheduled_at` ON `messages` (`status`, \
    `scheduled_at`)
    """,
    // message_recipients
    """
    CREATE TABLE IF NOT EXISTS `message_recipients` (`message_id` TEXT NOT NULL, `recipient_did` \
    TEXT NOT NULL, `status` TEXT NOT NULL, `updated_at` INTEGER NOT NULL, `sent_at` INTEGER, PRIMARY \
    KEY(`message_id`, `recipient_did`), FOREIGN KEY(`message_id`) REFERENCES `messages`(`id`) ON \
    UPDATE NO ACTION ON DELETE CASCADE )
    """,
    // message_reactions
    """
    CREATE TABLE IF NOT EXISTS `message_reactions` (`message_id` TEXT NOT NULL, `reactor_did` TEXT \
    NOT NULL, `emoji` TEXT, `at` INTEGER NOT NULL, PRIMARY KEY(`message_id`, `reactor_did`), \
    FOREIGN KEY(`message_id`) REFERENCES `messages`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )
    """,
    // message_pending_ops
    """
    CREATE TABLE IF NOT EXISTS `message_pending_ops` (`target_sender_did` TEXT NOT NULL, \
    `target_wire_id` TEXT NOT NULL, `kind` TEXT NOT NULL, `actor_did` TEXT NOT NULL, \
    `conversation_id` TEXT NOT NULL, `payload` TEXT NOT NULL, `at` INTEGER NOT NULL, `received_at` \
    INTEGER NOT NULL, PRIMARY KEY(`target_sender_did`, `target_wire_id`, `kind`, `actor_did`), \
    FOREIGN KEY(`conversation_id`) REFERENCES `conversations`(`id`) ON UPDATE NO ACTION ON DELETE \
    CASCADE )
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_message_pending_ops_conversation_id_actor_did_received_at` \
    ON `message_pending_ops` (`conversation_id`, `actor_did`, `received_at`)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_message_pending_ops_received_at` ON `message_pending_ops` \
    (`received_at`)
    """,
    // message_control_outbox
    """
    CREATE TABLE IF NOT EXISTS `message_control_outbox` (`kind` TEXT NOT NULL, `conversation_id` \
    TEXT NOT NULL, `target_sender_did` TEXT NOT NULL, `target_wire_id` TEXT NOT NULL, \
    `recipient_did` TEXT NOT NULL, `queued_at` INTEGER NOT NULL, `payload` TEXT, `removal` \
    INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(`kind`, `conversation_id`, `target_sender_did`, \
    `target_wire_id`, `recipient_did`), FOREIGN KEY(`conversation_id`) REFERENCES `conversations`(`id`) ON UPDATE NO ACTION ON DELETE \
    CASCADE )
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_message_control_outbox_conversation_id` ON \
    `message_control_outbox` (`conversation_id`)
    """,
    // message_tombstones
    """
    CREATE TABLE IF NOT EXISTS `message_tombstones` (`sender_did` TEXT NOT NULL, `message_id` TEXT \
    NOT NULL, `conversation_id` TEXT NOT NULL, `created_at` INTEGER NOT NULL, `purge_at` INTEGER, \
    PRIMARY KEY(`sender_did`, `message_id`), FOREIGN KEY(`conversation_id`) REFERENCES \
    `conversations`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_message_tombstones_conversation_id` ON `message_tombstones` \
    (`conversation_id`)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_message_tombstones_purge_at` ON `message_tombstones` \
    (`purge_at`)
    """,
    // link_preview_thumbs
    """
    CREATE TABLE IF NOT EXISTS `link_preview_thumbs` (`message_id` TEXT NOT NULL, `thumb` BLOB NOT \
    NULL, PRIMARY KEY(`message_id`), FOREIGN KEY(`message_id`) REFERENCES `messages`(`id`) ON \
    UPDATE NO ACTION ON DELETE CASCADE )
    """,
    // conversations
    """
    CREATE TABLE IF NOT EXISTS `conversations` (`id` TEXT NOT NULL, `display_name` TEXT, \
    `participants` TEXT NOT NULL, `unread_count` INTEGER NOT NULL, `is_pinned` INTEGER NOT NULL, \
    `muted_until` INTEGER, `timestamp` INTEGER NOT NULL, `type` TEXT NOT NULL, `status` TEXT \
    NOT NULL, `org_id` TEXT, `logo_url` TEXT, `disappear_secs` INTEGER NOT NULL DEFAULT 0, \
    `disappear_rev` INTEGER NOT NULL DEFAULT 0, `name_rev` INTEGER NOT NULL DEFAULT 0, `avatar_rev` INTEGER NOT NULL DEFAULT 0, `has_avatar` \
    INTEGER NOT NULL DEFAULT 0, `share_avatar` INTEGER NOT NULL DEFAULT 1, `verified_via` \
    TEXT, `verified_at` INTEGER, \
    `scan_intake` TEXT, `scan_nonce` TEXT, `pair_secret` TEXT, `is_hidden` INTEGER NOT NULL DEFAULT 0, `marked_unread` \
    INTEGER NOT NULL DEFAULT 0, `unread_mention` INTEGER NOT NULL DEFAULT 0, `mention_alerted` INTEGER NOT NULL DEFAULT 0, `blocked` INTEGER NOT NULL DEFAULT 0, `is_archived` INTEGER NOT NULL DEFAULT 0, \
    `draft_text` TEXT, `draft_reply_to_id` TEXT, `draft_at` INTEGER, PRIMARY KEY(`id`))
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_conversations_timestamp` ON `conversations` (`timestamp`)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_conversations_type` ON `conversations` (`type`)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_conversations_is_pinned` ON `conversations` (`is_pinned`)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_conversations_status` ON `conversations` (`status`)
    """,
    // conversation_avatars
    """
    CREATE TABLE IF NOT EXISTS `conversation_avatars` (`conversation_id` TEXT NOT NULL, `jpeg` BLOB \
    NOT NULL, PRIMARY KEY(`conversation_id`), FOREIGN KEY(`conversation_id`) REFERENCES \
    `conversations`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )
    """,
    // contacts
    """
    CREATE TABLE IF NOT EXISTS `contacts` (`id` TEXT NOT NULL, `display_name` TEXT NOT NULL, `did` \
    TEXT NOT NULL, `nickname` TEXT, PRIMARY KEY(`id`))
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_contacts_display_name` ON `contacts` (`display_name`)
    """,
    """
    CREATE UNIQUE INDEX IF NOT EXISTS `index_contacts_did` ON `contacts` (`did`)
    """,
    // contact_pictures
    """
    CREATE TABLE IF NOT EXISTS `contact_pictures` (`conversation_id` TEXT NOT NULL, `jpeg` BLOB \
    NOT NULL, `rev` INTEGER NOT NULL, PRIMARY KEY(`conversation_id`), FOREIGN KEY(`conversation_id`) \
    REFERENCES `conversations`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )
    """,
    // inbox_journal
    """
    CREATE TABLE IF NOT EXISTS `inbox_journal` (`frame_digest` TEXT NOT NULL, `sender_did` TEXT \
    NOT NULL, `message_id` TEXT NOT NULL, `payload` TEXT, `state` TEXT NOT NULL, `attempts` \
    INTEGER NOT NULL, `received_at` INTEGER NOT NULL, PRIMARY KEY(`frame_digest`))
    """,
    """
    CREATE UNIQUE INDEX IF NOT EXISTS `index_inbox_journal_sender_did_message_id` ON \
    `inbox_journal` (`sender_did`, `message_id`)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_inbox_journal_state_received_at` ON `inbox_journal` \
    (`state`, `received_at`)
    """,
    // pending_invitations
    """
    CREATE TABLE IF NOT EXISTS `pending_invitations` (`invite_id` TEXT NOT NULL, `sender_did` TEXT \
    NOT NULL, `sender_name` TEXT NOT NULL, `receiver_did` TEXT NOT NULL, `received_at` INTEGER NOT \
    NULL, PRIMARY KEY(`invite_id`, `sender_did`))
    """,
    // group_invites
    """
    CREATE TABLE IF NOT EXISTS `group_invites` (`id` TEXT NOT NULL, `group_id` TEXT NOT NULL, \
    `invitee_pairwise_did` TEXT NOT NULL, `inviter_group_did` TEXT NOT NULL, `nonce` TEXT NOT \
    NULL, `contact_name` TEXT NOT NULL, `created_at` INTEGER NOT NULL, `status` TEXT NOT NULL, \
    `accepter_group_did` TEXT, PRIMARY KEY(`id`))
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_group_invites_group_id` ON `group_invites` (`group_id`)
    """,
    """
    CREATE UNIQUE INDEX IF NOT EXISTS `index_group_invites_nonce` ON `group_invites` (`nonce`)
    """,
    // incoming_group_invites
    """
    CREATE TABLE IF NOT EXISTS `incoming_group_invites` (`id` TEXT NOT NULL, `group_id` TEXT NOT \
    NULL, `inviter_group_did` TEXT NOT NULL, `inviter_pairwise_did` TEXT NOT NULL, `inviter_name` \
    TEXT NOT NULL, `group_name` TEXT, `nonce` TEXT NOT NULL, `received_at` INTEGER NOT NULL, \
    `status` TEXT NOT NULL, `admin_did` TEXT, `rk` TEXT, `timer_secs` INTEGER, `timer_rev` \
    INTEGER, PRIMARY KEY(`id`))
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_incoming_group_invites_group_id` ON `incoming_group_invites` \
    (`group_id`)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_incoming_group_invites_nonce` ON `incoming_group_invites` \
    (`nonce`)
    """,
    // group_members
    """
    CREATE TABLE IF NOT EXISTS `group_members` (`group_id` TEXT NOT NULL, `group_did` TEXT NOT \
    NULL, `display_name` TEXT NOT NULL, `is_self` INTEGER NOT NULL, `added_at` INTEGER NOT NULL, \
    `added_by_did` TEXT, `left_at` INTEGER, `left_reason` TEXT, `admin_did` TEXT, `name_rev` INTEGER \
    NOT NULL DEFAULT 0, PRIMARY KEY(`group_id`, `group_did`))
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_group_members_group_id` ON `group_members` (`group_id`)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_group_members_group_did` ON `group_members` (`group_did`)
    """,
    // group_roster_outbox
    """
    CREATE TABLE IF NOT EXISTS `group_roster_outbox` (`group_id` TEXT NOT NULL, `recipient_did` \
    TEXT NOT NULL, `queued_at` INTEGER NOT NULL, PRIMARY KEY(`group_id`, `recipient_did`))
    """,
    // group_leave_outbox
    """
    CREATE TABLE IF NOT EXISTS `group_leave_outbox` (`group_id` TEXT NOT NULL, `recipient_did` \
    TEXT NOT NULL, `our_group_did` TEXT NOT NULL, `queued_at` INTEGER NOT NULL, `erase` INTEGER \
    NOT NULL, `successor_did` TEXT, PRIMARY KEY(`group_id`, `our_group_did`, `recipient_did`))
    """,
    // chat_delete_outbox
    """
    CREATE TABLE IF NOT EXISTS `chat_delete_outbox` (`our_did` TEXT NOT NULL, `peer_did` TEXT NOT \
    NULL, `queued_at` INTEGER NOT NULL, PRIMARY KEY(`our_did`, `peer_did`))
    """,
    // group_remove_outbox
    """
    CREATE TABLE IF NOT EXISTS `group_remove_outbox` (`group_id` TEXT NOT NULL, `removed_did` TEXT \
    NOT NULL, `recipient_did` TEXT NOT NULL, `our_group_did` TEXT NOT NULL, `queued_at` INTEGER \
    NOT NULL, PRIMARY KEY(`group_id`, `removed_did`, `recipient_did`))
    """,
    // group_invite_answer_outbox
    """
    CREATE TABLE IF NOT EXISTS `group_invite_answer_outbox` (`group_id` TEXT NOT NULL, `nonce` \
    TEXT NOT NULL, `inviter_group_did` TEXT NOT NULL, `our_group_did` TEXT NOT NULL, \
    `our_pairwise_did` TEXT NOT NULL, `queued_at` INTEGER NOT NULL, PRIMARY KEY(`group_id`, \
    `nonce`))
    """,
    // group_pending_removals
    """
    CREATE TABLE IF NOT EXISTS `group_pending_removals` (`id` INTEGER PRIMARY KEY AUTOINCREMENT \
    NOT NULL, `group_id` TEXT NOT NULL, `sender_did` TEXT NOT NULL, `removed_did` TEXT NOT NULL, \
    `received_at` INTEGER NOT NULL)
    """,
    """
    CREATE UNIQUE INDEX IF NOT EXISTS \
    `index_group_pending_removals_group_id_sender_did_removed_did` ON `group_pending_removals` \
    (`group_id`, `sender_did`, `removed_did`)
    """,
    // group_pending_frames
    """
    CREATE TABLE IF NOT EXISTS `group_pending_frames` (`id` INTEGER PRIMARY KEY AUTOINCREMENT \
    NOT NULL, `group_id` TEXT NOT NULL, `sender_did` TEXT NOT NULL, `wire_id` TEXT NOT NULL, \
    `frame` TEXT NOT NULL, `received_at` INTEGER NOT NULL, FOREIGN KEY(`group_id`) REFERENCES \
    `conversations`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )
    """,
    """
    CREATE UNIQUE INDEX IF NOT EXISTS `index_group_pending_frames_group_id_sender_did_wire_id` \
    ON `group_pending_frames` (`group_id`, `sender_did`, `wire_id`)
    """,
    // ended_group_memberships
    """
    CREATE TABLE IF NOT EXISTS `ended_group_memberships` (`our_group_did` TEXT NOT NULL, \
    `group_id` TEXT NOT NULL, `reason` TEXT NOT NULL, `ended_at` INTEGER NOT NULL, \
    `keys_deleted_at` INTEGER, PRIMARY KEY(`our_group_did`))
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_ended_group_memberships_group_id` ON \
    `ended_group_memberships` (`group_id`)
    """,
    // attachments
    """
    CREATE TABLE IF NOT EXISTS `attachments` (`id` TEXT NOT NULL, `message_id` TEXT NOT NULL, \
    `conversation_id` TEXT NOT NULL, `message_timestamp` INTEGER NOT NULL, \
    `item_index` INTEGER NOT NULL, `kind` TEXT NOT NULL, `media_type` TEXT NOT NULL, \
    `sniffed_type` TEXT, `filename` TEXT, `size` INTEGER NOT NULL, `padded_size` INTEGER NOT NULL, \
    `width` INTEGER, `height` INTEGER, `duration_ms` INTEGER, `blob_id` TEXT, `blob_key` BLOB, \
    `digest` BLOB, `local_file` TEXT, `source_uri` TEXT, `transfer_state` TEXT NOT NULL, \
    `transferred_bytes` INTEGER NOT NULL DEFAULT 0, `upload_url` TEXT, `uploaded_at` INTEGER, \
    `peer_fetch_state` TEXT, `peer_delete_state` TEXT, PRIMARY KEY(`id`), FOREIGN \
    KEY(`message_id`) REFERENCES `messages`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )
    """,
    """
    CREATE UNIQUE INDEX IF NOT EXISTS `index_attachments_message_id_item_index` ON `attachments` \
    (`message_id`, `item_index`)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_attachments_blob_id` ON `attachments` (`blob_id`)
    """,
    """
    CREATE INDEX IF NOT EXISTS \
    `index_attachments_conversation_id_message_timestamp_message_id_item_index` ON `attachments` \
    (`conversation_id` ASC, `message_timestamp` DESC, `message_id` DESC, `item_index` ASC)
    """,
    // attachment_previews
    """
    CREATE TABLE IF NOT EXISTS `attachment_previews` (`attachment_id` TEXT NOT NULL, `thumb` BLOB, \
    `waveform` BLOB, PRIMARY KEY(`attachment_id`), FOREIGN KEY(`attachment_id`) REFERENCES \
    `attachments`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )
    """,
    // whistle_features
    """
    CREATE TABLE IF NOT EXISTS `whistle_features` (`conversation_id` TEXT NOT NULL, \
    `supports_attachments` INTEGER NOT NULL, `receive` TEXT NOT NULL, `max_bytes` INTEGER NOT \
    NULL, PRIMARY KEY(`conversation_id`), FOREIGN KEY(`conversation_id`) REFERENCES \
    `conversations`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )
    """,
    // ratchet_accounts
    """
    CREATE TABLE IF NOT EXISTS `ratchet_accounts` (`our_did` TEXT NOT NULL, `account` BLOB NOT \
    NULL, `created_at` INTEGER NOT NULL, PRIMARY KEY(`our_did`))
    """,
    // ratchet_sessions
    """
    CREATE TABLE IF NOT EXISTS `ratchet_sessions` (`session_id` TEXT NOT NULL, `our_did` TEXT NOT \
    NULL, `peer_did` TEXT NOT NULL, `session` BLOB NOT NULL, `created_at` INTEGER NOT NULL, \
    `last_rx_at` INTEGER NOT NULL, PRIMARY KEY(`session_id`))
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_ratchet_sessions_our_did_peer_did` ON `ratchet_sessions` \
    (`our_did`, `peer_did`)
    """,
    // ratchet_peers
    """
    CREATE TABLE IF NOT EXISTS `ratchet_peers` (`our_did` TEXT NOT NULL, `peer_did` TEXT NOT NULL, \
    `peer_ik` BLOB, `last_init_time` INTEGER NOT NULL, `init_sent_at` INTEGER NOT NULL, \
    `resend_owed` INTEGER NOT NULL DEFAULT 0, `resend_have_until` INTEGER, `hello_owed` INTEGER \
    NOT NULL DEFAULT 0, PRIMARY KEY(`our_did`, `peer_did`))
    """,
    // hidden_code
    """
    CREATE TABLE IF NOT EXISTS `hidden_code` (`id` INTEGER NOT NULL, `salt` BLOB NOT NULL, `tag` \
    BLOB NOT NULL, PRIMARY KEY(`id`))
    """,
    // account
    """
    CREATE TABLE IF NOT EXISTS `account` (`id` INTEGER NOT NULL, `display_name` TEXT, `avatar` \
    TEXT, `mediator_did` TEXT, `name_rev` INTEGER NOT NULL DEFAULT 0, `avatar_rev` INTEGER NOT NULL DEFAULT 0, \
    `wake_pad_seed` TEXT, PRIMARY KEY(`id`))
    """,
    // account_avatar
    """
    CREATE TABLE IF NOT EXISTS `account_avatar` (`id` INTEGER NOT NULL, `jpeg` BLOB NOT NULL, \
    PRIMARY KEY(`id`))
    """,
    // calls
    """
    CREATE TABLE IF NOT EXISTS `calls` (`call_id` TEXT NOT NULL, `conversation_id` TEXT NOT NULL, \
    `direction` TEXT NOT NULL, `media` TEXT NOT NULL, `outcome` TEXT NOT NULL, `created_at` \
    INTEGER NOT NULL, `connected_at` INTEGER, `ended_at` INTEGER, PRIMARY KEY(`call_id`), \
    FOREIGN KEY(`conversation_id`) REFERENCES `conversations`(`id`) ON UPDATE NO ACTION ON \
    DELETE CASCADE )
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_calls_conversation_id` ON `calls` (`conversation_id`)
    """,
  ]

  /// The call-id dedupe set (`docs/protocols/calls.md`, "On the device"), which differs from Room's
  /// `call_seen` on purpose: Android's holds `call_hash` (the SHA-256 of the call id) and
  /// `expires_at`, where this one holds the call id and `seen_at`. `SchemaParityTests` leaves it
  /// out of the comparison.
  static let callStatements: [String] = [
    """
    CREATE TABLE IF NOT EXISTS `call_seen` (`call_id` TEXT NOT NULL, `ended` INTEGER NOT NULL, \
    `seen_at` INTEGER NOT NULL, PRIMARY KEY(`call_id`))
    """,
    // The group calls a group announced (`docs/protocols/group-calls.md`): one row per `call_id`,
    // with the member that started it, the secret its room derives from (blanked when the call
    // ends or after 12 hours), whether it carries video, when it started and ended, whether this
    // device started it, and when it last joined it. Android keeps the same table in a shape of
    // its own.
    """
    CREATE TABLE IF NOT EXISTS `group_calls` (`call_id` TEXT NOT NULL, `group_id` TEXT NOT NULL, \
    `starter_did` TEXT NOT NULL, `secret` TEXT, `video` INTEGER NOT NULL, `started_at` INTEGER NOT \
    NULL, `ended_at` INTEGER, `own` INTEGER NOT NULL, `joined_at` INTEGER DEFAULT -1, PRIMARY KEY(`call_id`), \
    FOREIGN KEY(`group_id`) REFERENCES `conversations`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )
    """,
    // The ring keys of the group DIDs (`docs/protocols/group-calls.md`, "Ring wake"): our row
    // holds the key our DID in the group is rung with and its `n`; a member's row holds that DID's
    // key and `sent_n`, the `n` of our key queued to it. Version 41 added it. Never carried in a
    // backup.
    """
    CREATE TABLE IF NOT EXISTS `group_ring_keys` (`group_id` TEXT NOT NULL, `did` TEXT NOT NULL, \
    `key` BLOB, `n` INTEGER, `sent_n` INTEGER, PRIMARY KEY(`group_id`, `did`), FOREIGN \
    KEY(`group_id`) REFERENCES `conversations`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )
    """,
  ]

  /// The mailboxes of the maximum anonymity mode (`docs/protocols/mailboxes.md`): one row per
  /// mailbox DID, with the conversation it serves (none while its invite waits), the key its wake
  /// tags derive from, its state, the mediator's last accepted AUTH, the count of restores its AUTH
  /// carries and, for a chat moved off an older DID, that DID (`replaces`), when its rebind was
  /// sent and confirmed and when the old DID is closed (`old_close_at`). A chat moved back off a mailbox
  /// to a DID of the main account names that DID in `moves_to`, and uses the same three times.
  ///
  /// Room's table has the same columns, but for the three iOS keeps for itself (`renew_due_at`, the
  /// paced `close_at` of a closed mailbox and `orphan_seen_at`), and with `wake_key` as the text of
  /// its base64url and `state` as `PREPARING`, `ACTIVE` or `CLOSING`. A backup writes and reads
  /// Android's shape (`AndroidMailboxRow`); `last_traffic_at`, `renew_epoch` and `renew_not_before`
  /// are Android's own bookkeeping, which iOS carries but never reads.
  static let mailboxStatements: [String] = [
    """
    CREATE TABLE IF NOT EXISTS `mailboxes` (`did` TEXT NOT NULL, `conversation` TEXT, `wake_key` \
    BLOB NOT NULL, `state` TEXT NOT NULL, `established` INTEGER NOT NULL DEFAULT 0, \
    `last_auth_at` INTEGER NOT NULL DEFAULT 0, `last_traffic_at` INTEGER NOT NULL DEFAULT 0, \
    `gen` INTEGER NOT NULL DEFAULT 0, `replaces` TEXT, `rebind_sent_at` INTEGER NOT NULL DEFAULT 0, \
    `confirmed_at` INTEGER NOT NULL DEFAULT 0, `old_close_at` INTEGER NOT NULL DEFAULT 0, \
    `renew_epoch` TEXT, `renew_not_before` INTEGER NOT NULL DEFAULT 0, \
    `renew_due_at` INTEGER NOT NULL DEFAULT 0, `close_at` INTEGER NOT NULL DEFAULT 0, \
    `orphan_seen_at` INTEGER NOT NULL DEFAULT 0, `moves_to` TEXT, PRIMARY KEY(`did`))
    """,
    // The successor of a group member who moved to a new group DID, so a removal that names the
    // retired DID finds them (`group_member_moves`), and the earliest the leave frames of one of
    // our DIDs of a moving group may leave (`group_leave_delay`)
    """
    CREATE TABLE IF NOT EXISTS `group_member_moves` (`group_id` TEXT NOT NULL, `from_did` TEXT \
    NOT NULL, `to_did` TEXT NOT NULL, PRIMARY KEY(`group_id`, `from_did`))
    """,
    """
    CREATE TABLE IF NOT EXISTS `group_leave_delay` (`group_id` TEXT NOT NULL, `our_group_did` \
    TEXT NOT NULL, `not_before` INTEGER NOT NULL, PRIMARY KEY(`group_id`, `our_group_did`))
    """,
  ]

  /// The wallet of the payment tokens (`docs/protocols/pay.md`), which Android keeps in its own
  /// schema. Part of the base schema: nothing is installed from before it. `pay_tokens` holds a
  /// batch's tokens, a spent one with its bytes emptied (`state` 1), so the month stays known as
  /// issued; `pay_pending_issue` the blinding state and the request bytes of a batch asked for and
  /// not yet answered, so a request sent again is the same bytes; `pay_funded` the marks this
  /// install set, each with the socket it went on (`main`, or the mailbox DID); `pay_codes` the activation codes the person redeemed, in Room's own shape: a backup carries
  /// `pay_codes` and none of the others, and the parity check leaves the others out.
  static let payStatements: [String] = [
    """
    CREATE TABLE IF NOT EXISTS `pay_tokens` (`id` INTEGER NOT NULL, `epoch` TEXT NOT NULL, \
    `token` BLOB NOT NULL, `state` INTEGER NOT NULL DEFAULT 0, `did` TEXT, `kind` TEXT, \
    PRIMARY KEY(`id`))
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_pay_tokens_epoch_state` ON `pay_tokens` (`epoch`, `state`)
    """,
    """
    CREATE TABLE IF NOT EXISTS `pay_pending_issue` (`epoch` TEXT NOT NULL, `state` BLOB NOT \
    NULL, `request` BLOB NOT NULL, PRIMARY KEY(`epoch`))
    """,
    """
    CREATE TABLE IF NOT EXISTS `pay_funded` (`did` TEXT NOT NULL, `kind` TEXT NOT NULL, `epoch` \
    TEXT NOT NULL, `socket` TEXT NOT NULL, PRIMARY KEY(`did`, `kind`, `epoch`))
    """,
    """
    CREATE TABLE IF NOT EXISTS `pay_codes` (`kind` TEXT NOT NULL, `code` TEXT NOT NULL, \
    PRIMARY KEY(`kind`, `code`))
    """,
  ]

  /// The devices of an account that runs on several (navia's `docs/protocol.md`, 2.7 and 7.6).
  /// `device_lists` holds one signed list per root: a peer's, or our own (`own`), with its
  /// version, tag and blob. `devices` holds the devices those lists name, each under one root,
  /// with the ratchet identity key the list pins; a device the root removed stays with its
  /// `retired_at`, so a late frame from it is dropped and no roster brings it back, and the
  /// `this_device` row is this device's own DID under one of our roots. `spares_in` is the spare
  /// bundle a peer DID parked with one of our DIDs, `spares_out` the one we parked with a peer and
  /// whether it was used since. `own_devices` names the other devices of this account and the link
  /// pair that reaches each; `sync_outbox` is the queue of items for them and `sync_revs` the
  /// highest revision applied of each chat's `conv` item and of `settings`.
  ///
  /// `ring_tokens` holds, on a linked device, the call ring token the main device gave for each DID
  /// of a contact (`sync ring`), and `ring_given` on the main device which of them each linked
  /// device has been given. Version 35 added them.
  ///
  /// `pending_unlinks` is a removed linked device whose `unlink` the mediator has not taken yet,
  /// with the pair it is owed over; the pair stays open until it is. Version 39 added it.
  ///
  /// `device_closings` holds, on the main device, the closings its linked devices signed for their
  /// DIDs (`ClosingStore`). Version 45 added it.
  ///
  /// The tables follow the Room schema 31 of the same lane. A backup carries `device_lists`,
  /// `devices` and `own_devices`, never the spares or the outbox (`ExportScope`).
  static let deviceStatements: [String] = [
    """
    CREATE TABLE IF NOT EXISTS `device_lists` (`root_did` TEXT NOT NULL, `own` INTEGER NOT NULL \
    DEFAULT 0, `version` INTEGER NOT NULL, `tag` TEXT NOT NULL, `blob` BLOB NOT NULL, PRIMARY \
    KEY(`root_did`))
    """,
    """
    CREATE TABLE IF NOT EXISTS `devices` (`root_did` TEXT NOT NULL, `device_did` TEXT NOT NULL, \
    `ik` BLOB NOT NULL, `this_device` INTEGER NOT NULL DEFAULT 0, `retired_at` INTEGER, \
    `owner_device_id` TEXT, `provisional` INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(`device_did`))
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_devices_root_did` ON `devices` (`root_did`)
    """,
    """
    CREATE TABLE IF NOT EXISTS `spares_in` (`peer_did` TEXT NOT NULL, `our_did` TEXT NOT NULL, \
    `otk` TEXT NOT NULL, `kem` TEXT NOT NULL, `caps` INTEGER NOT NULL, `received_at` INTEGER NOT \
    NULL, PRIMARY KEY(`peer_did`, `our_did`))
    """,
    """
    CREATE TABLE IF NOT EXISTS `spares_out` (`our_did` TEXT NOT NULL, `peer_did` TEXT NOT NULL, \
    `otk` TEXT NOT NULL, `parked_at` INTEGER NOT NULL, `consumed_at` INTEGER, PRIMARY \
    KEY(`our_did`, `peer_did`))
    """,
    """
    CREATE TABLE IF NOT EXISTS `own_devices` (`id` TEXT NOT NULL, `name` TEXT NOT NULL, \
    `platform` TEXT NOT NULL, `main` INTEGER NOT NULL DEFAULT 0, `link_our_did` TEXT NOT NULL, \
    `link_peer_did` TEXT NOT NULL, PRIMARY KEY(`id`))
    """,
    """
    CREATE TABLE IF NOT EXISTS `sync_outbox` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, \
    `device_id` TEXT NOT NULL, `kind` TEXT NOT NULL, `conversation_id` TEXT, `body` TEXT NOT \
    NULL, `queued_at` INTEGER NOT NULL)
    """,
    """
    CREATE INDEX IF NOT EXISTS `index_sync_outbox_device_id` ON `sync_outbox` (`device_id`)
    """,
    """
    CREATE TABLE IF NOT EXISTS `sync_revs` (`key` TEXT NOT NULL, `rev` INTEGER NOT NULL, PRIMARY \
    KEY(`key`))
    """,
    """
    CREATE TABLE IF NOT EXISTS `ring_tokens` (`callee` TEXT NOT NULL, `token` BLOB NOT NULL, \
    PRIMARY KEY(`callee`))
    """,
    """
    CREATE TABLE IF NOT EXISTS `ring_given` (`device_id` TEXT NOT NULL, `callee` TEXT NOT NULL, \
    PRIMARY KEY(`device_id`, `callee`))
    """,
    """
    CREATE TABLE IF NOT EXISTS `pending_unlinks` (`device_id` TEXT NOT NULL, `link_our_did` TEXT \
    NOT NULL, `link_peer_did` TEXT NOT NULL, PRIMARY KEY(`device_id`))
    """,
    """
    CREATE TABLE IF NOT EXISTS `device_closings` (`did` TEXT NOT NULL, `own_device_id` TEXT NOT \
    NULL, `via` TEXT NOT NULL, `sig` BLOB NOT NULL, `account` INTEGER NOT NULL, `link` INTEGER \
    NOT NULL, `owed_at` INTEGER, PRIMARY KEY(`did`))
    """,
  ]

  /// The diagnostic log: one row per event line, `t` being the line's own time (UTC seconds,
  /// floored to 600) for the sweep. `n` only keeps the order of insertion: the sequence number
  /// inside a line restarts with each process run. Version 38 added it.
  static let diagStatements: [String] = [
    """
    CREATE TABLE IF NOT EXISTS `diag_event` (`n` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, \
    `t` INTEGER NOT NULL, `line` TEXT NOT NULL)
    """
  ]

  /// Runs `statements` and the other groups on `db`.
  static func create(_ db: Database) throws {
    for statement in statements + callStatements + payStatements + mailboxStatements
      + deviceStatements + diagStatements
    {
      try db.execute(sql: statement)
    }
  }

  /// One step from a schema version to the next.
  struct Migration: Sendable {
    let from: Int
    let to: Int
    /// The tables the step rebuilds, and those that refer to one of them. Only these are checked
    /// for a reference to nothing: a check of the whole file reads every page of it, and one
    /// damaged page would then keep the file from ever opening.
    let rebuilds: [String]
    let run: @Sendable (Database) throws -> Void
  }

  /// Every step from version 41, the first public release's.
  static let migrations: [Migration] = [
    // A call stored before this cannot say whether this device was in it, so it reads the default,
    // `GroupCall.joinNotKept`, and none reads as missed. The default rewrites no row: a step that
    // read the table would fail for good on one damaged page of it. A new row stores its own value.
    Migration(from: 41, to: 42, rebuilds: []) { db in
      try db.execute(sql: "ALTER TABLE `group_calls` ADD COLUMN `joined_at` INTEGER DEFAULT -1")
    },
    // The picture the user puts on a contact. A new table only, so no row is read
    Migration(from: 42, to: 43, rebuilds: []) { db in
      try db.execute(
        sql: """
          CREATE TABLE IF NOT EXISTS `contact_pictures` (`conversation_id` TEXT NOT NULL, `jpeg` BLOB \
          NOT NULL, `rev` INTEGER NOT NULL, PRIMARY KEY(`conversation_id`), FOREIGN KEY(`conversation_id`) \
          REFERENCES `conversations`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE )
          """)
    },
    // Who a leave of ours names as the group's next admin. A column with no default rewrites no row,
    // so a leave queued before this goes out naming nobody
    Migration(from: 43, to: 44, rebuilds: []) { db in
      try db.execute(sql: "ALTER TABLE `group_leave_outbox` ADD COLUMN `successor_did` TEXT")
    },
    // The closings of linked devices' DIDs, and whether a queued list tells of a removal: one
    // queued before the upgrade tells of none
    Migration(from: 44, to: 45, rebuilds: []) { db in
      try db.execute(
        sql: """
          CREATE TABLE IF NOT EXISTS `device_closings` (`did` TEXT NOT NULL, `own_device_id` TEXT \
          NOT NULL, `via` TEXT NOT NULL, `sig` BLOB NOT NULL, `account` INTEGER NOT NULL, `link` \
          INTEGER NOT NULL, `owed_at` INTEGER, PRIMARY KEY(`did`))
          """)
      try db.execute(
        sql: "ALTER TABLE `message_control_outbox` ADD COLUMN `removal` INTEGER NOT NULL DEFAULT 0")
    },
  ]

  /// Leaves the database `writer` opens at `version`, with everything it held.
  ///
  /// - A database with no schema and no version is new: the statements run.
  /// - A database at `version` is left as it is.
  /// - An older one goes through `migrations`, each step in one transaction with its version
  ///   number, so a step cut short runs again at the next open.
  /// - Any other database is left untouched: one of a newer build, one no step starts from and one
  ///   that never had a version.
  ///
  /// A passphrase that does not open the file fails before this runs, when the pool opens it.
  ///
  /// - Throws: `ChatsUnreadableError` for a database of a newer build, and `ChatsDamagedError` for
  ///   any other this build has no way to read, before anything is written; otherwise what reading
  ///   the version or running a statement throws.
  static func apply(to writer: some DatabaseWriter, migrations: [Migration] = migrations) throws {
    // On the writer's own connection: a reader opened before the schema exists would keep its
    // empty schema
    let stored = try writer.writeWithoutTransaction(readStored)
    if stored.version == version { return }

    guard stored.version != 0 || stored.hasSchema else {
      return try writer.write { db in
        try create(db)
        try db.execute(sql: "PRAGMA user_version = \(version)")
      }
    }

    var steps: [Migration] = []
    while let step = migrations.first(where: { $0.from == steps.last?.to ?? stored.version }) {
      steps.append(step)
    }
    // A version with no tables is no file of ours, and a step has nothing to start from
    guard steps.last?.to == version, stored.hasSchema else {
      NyxLog(.persistence).warning(
        "The database is at schema version \(stored.version), which this build cannot read")
      // An update helps only against a newer build's file
      throw stored.version > version ? ChatsUnreadableError() : ChatsDamagedError()
    }
    try writer.writeWithoutTransaction { db in
      // A step that rebuilds a table drops the old one, which would take the rows that refer to it
      try db.execute(sql: "PRAGMA foreign_keys = OFF")
      defer { try? db.execute(sql: "PRAGMA foreign_keys = ON") }
      for step in steps {
        try db.inTransaction {
          try step.run(db)
          for table in step.rebuilds { try db.checkForeignKeys(in: table) }
          try db.execute(sql: "PRAGMA user_version = \(step.to)")
          return .commit
        }
      }
    }
  }

  /// Reads what `db` holds.
  private static func readStored(_ db: Database) throws -> Stored {
    Stored(
      version: try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0,
      hasSchema: try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM sqlite_master)")
        ?? false)
  }

  /// What a database holds before `apply(to:)` acts on it.
  struct Stored {
    /// `PRAGMA user_version`, 0 for a file that never had one.
    let version: Int
    /// Whether `sqlite_master` lists any object.
    let hasSchema: Bool
  }
}
