# Test fixture provenance

The files in this directory pin contracts shared with nyx-android and the gateway. Each one is a
byte-for-byte copy of its Android source, or what nyx-android's own code wrote for the inputs of a
generator script; never edit one by hand. `.gitattributes` marks this directory `-text`, so git
never converts line endings in a fixture.

`Fixtures` (module `NyxFixtures`, `Tests/Support/Fixtures.swift`) locates them from a test in
NyxCore or NyxKit.

The `body_*.json` files are DIDComm message bodies. The Android tests that pin them build them in
code with `org.json`, so each of these is the text `JSONObject.toString()` writes for the named
test's body, with `\/` written as `/` as `AttachmentDescriptorCodecTest.compact()` writes it:
compact, the members in the order the test puts them, no line ending. Only
`body_features_example.json` is a literal in its test, copied as written. Paths are under
`app/src/test/java/com/nyx/nyxchat/`. `body_whistle_accept.json` is the exception: the transport
generator below writes it, from a copy of the test's builder that the run checks against the test
source.

| File | Copied from (nyx-android path) | nyx-android commit | sha256 |
|---|---|---|---|
| `announce_v1.json` | `app/src/test/resources/announce_v1.json` | `7c15f372` | `89354f6e69499c03478defe31a4594d794cbd26f96b2405188189d772cde88bf` |
| `blob_fixture.json` | `app/src/test/resources/blob_fixture.json` | `f0c810e` | `6e5be1715eb7ae2ea295f514fb7e9f3c3aa1655296b725eacc656a4d6fb69b91` |
| `body_attachment_example.json` | `data/attachments/AttachmentDescriptorCodecTest.kt`: `compact(body(imageItem(), fileItem(), text = "The second page is the one I meant."))` | `f0c810e` | `53793d60b96d21b144637a99c73e9420509c519cfa3cb8c996a48540667ce42f` |
| `body_delivered.json` | `domain/message/handler/IncomingDeliveredReceiptHandlerTest.kt`: the body of `receipt(ids = listOf(MESSAGE_ID, OTHER_MESSAGE_ID))` | `f0c810e` | `cf37aa8f6063529adfc6c4c76dcc2b17f77752b89d41ddeffd3e9e00dc526f51` |
| `body_features_example.json` | `data/attachments/PeerFeaturesCodecTest.kt`: `EXAMPLE_BODY` | `f0c810e` | `d6b10b89b3c62293c1ab6c8d3b8135161864fa92cfd8b1f6243dc92650cd0609` |
| `body_fetch_status.json` | `domain/attachment/handler/IncomingFetchStatusHandlerTest.kt`: the body of `fetchStatus(items = listOf(0 to "fetched", 1 to "refused", 2 to "expired", 3 to "corrupt"))` | `f0c810e` | `af4b304725a515dfe9a1139a3dabf57bd2694a929a7f2602484a84da399abe4a` |
| `body_group_invite.json` | `domain/group/handler/IncomingGroupMessageHandlerTest.kt`: the body of `groupInviteMessage(groupName = "Projekat", inviterName = "Alice", adminDid = CREATOR_GROUP_DID)` | `f0c810e` | `057d6222486fe2cfd19c78f5133da705b2482588de1dda559b3940d279e74c58` |
| `body_group_invite_accept.json` | `domain/group/handler/IncomingGroupMessageHandlerTest.kt`: the body of `groupInviteAcceptMessage(accepterName = "Bobo")` | `f0c810e` | `b5675e04aba700b64f6ffca4c6a1a06cd6e8a65c9d893a24943c91ecd98d63c3` |
| `body_group_leave.json` | `domain/group/handler/IncomingGroupMessageHandlerTest.kt`: the body of `groupLeaveMessage()` | `f0c810e` | `620bff37e1aaaa71a462476481aa3e586b45fbed47d447910f20cdb0ac326587` |
| `body_group_members.json` | `domain/group/handler/IncomingGroupMessageHandlerTest.kt`: the body of `groupMembersMessage(GROUP_ID, listOf("Alice" to INVITER_GROUP_DID, "Bobo" to ACCEPTER_GROUP_DID, "Caty" to CREATOR_GROUP_DID), admin = mapOf(CREATOR_GROUP_DID to true))` | `f0c810e` | `32bdefc8346093e46fa271f9555011ae71f6ba4151eb3d84f79297f932e33b36` |
| `body_group_remove.json` | `domain/group/handler/IncomingGroupMessageHandlerTest.kt`: the body of `groupRemoveMessage()` | `f0c810e` | `b6cb9a1101367768540e385742292d14b72b95f5e3b6de2dc4819de0b1284e6a` |
| `body_invite.json` | `domain/invite/usecase/ProcessIncomingInvitationUseCaseTest.kt`: the body of `inviteJson()` | `f0c810e` | `8188a70dbf5a3261c794cb3128473654d694e98aa3f15764506274dd2275e3ea` |
| `body_whistle_close.json` | `data/repository/WhistleRepositoryImplTest.kt`: the body of `closeJson(note = CLOSE_NOTE)` | `f0c810e` | `6a13cbb5a53c2a5d86cc2cf0e97e8b7f366ac385a807c7ae249541dbbc540f76` |
| `body_whistle_close_source.json` | `data/repository/WhistleRepositoryImplTest.kt`: the body `closeWhistle(CONVERSATION_ID, WhistleCloseReason.SOURCE_LEFT)` sends | `f0c810e` | `32a3f1c6a5d162eed88024ac918b95dc6d6045a5573810684ab4337711033152` |
| `call_token_kat.json` | navia: `rust/navia-core/tests/fixtures/call_token_kat.json` at release 6.1.0, the known-answer vector of the call ring token and its verifier (RFC 7748 keys, both directions, the low-order peer keys that are refused; navia, not nyx-android; the column below is the navia commit) | `386cc30` | `e5cb2978eae6ed1be8b9ce641913871ac2b2b81d3106f6f4793981349be7f4dd` |
| `control_frames_fixture.json` | `app/src/test/resources/control_frames_fixture.json`: the control frames and body members of nyx-android's `docs/protocols/whistles.md` ("Messages, receipts and the ratchet") as nyx-android's reference script writes them (`control_frames_fixture_generator.py`), pinned in nyx-android by this hash; the SPA reuses it | `f61c2ec7` | `0705dcff7ddb48bddea69c0f7da0e3edbb6963f76e6903e0defe9e23c2a96d39` |
| `delete_frames_fixture.json` | `app/src/test/resources/delete_frames_fixture.json`: the `chat-delete` frame, the `group-leave` frame with and without `erase`, and the whistle `erase` frame of the delete on both sides | `dab7f7f5` | `f5b0b0cfea36c546a2cbd232e3884500f2471e932167d96a9f6849ffac1dc09b` |
| `devices_kat.json` | navia: `rust/navia-core/tests/fixtures/devices_kat.json` at release 6.2.0, the known-answer vector of the signed device list (a root key from RFC 8032, a list of two devices, an empty list; navia, not nyx-android; the column below is the navia commit) | `b42c3bd` | `72332cf7781e2eb6c6633941db399ba657563699954cfde35678d4fd8a88d2de` |
| `closing_kat.json` | navia: `rust/navia-core/tests/fixtures/closing_kat.json` at release 6.9.0, the known-answer vector of the closing of a DID (navia, not nyx-android; the column below is the navia commit) | `e3ef119` | `41cfd1607d279d9a85b17f9cadea5e95ab85be78d473c1950b33a5ee2ed4b2cd` |
| `directory_fixture.json` | navia-server: `tests/fixtures/directory_fixture.json`, the vector its signer wrote and its tests verify; nyx-android's `app/src/test/resources/directory_fixture.json` is a byte copy (navia-server, not nyx-android; the column below is the navia-server commit) | `6c58478` | `db07559a038bbbfdaaf06d7e493320c23b456bc8449bfcd89052529f0ffd701c` |
| `group_handover_fixture.json` | `app/src/test/resources/group_handover_fixture.json`: the `group-leave` frame of an admin who names the next one, and the inner message that says `adm` | `08bde87b` | `c885a054b9b406a565f8af8f52b9fe697ade40adf4ec652ab2a2e90a7349058c` |
| `mentions_fixture.json` | `app/src/test/resources/mentions_fixture.json`: the `mentions` member of a group message body and of a `message-edit` body, its structural validation (arrays that are kept or dropped whole) and the encode vectors, as nyx-android's `mentions_fixture_generator.py` writes them | `6f02dd9e` | `6487ff705ce4c9bba9d52a3e9f373931e25f991917ced01aabe515fc3e4ba4b6` |
| `profile_frames_fixture.json` | `app/src/test/resources/profile_frames_fixture.json`: the `profile` and `group-info` frames (name and picture registers), their `supersedes` and `next_rev` vectors, as nyx-android's `profile_frames_fixture_generator.py` writes them | `97aecf02` | `29471b5431c64d466c28c2d4fef52f648fa67bec737cc5b27603140b5f7a4748` |
| `ratchet-v3.json` | navia: `rust/navia-ratchet/tests/vectors/ratchet-v3.json`, the known-answer file of the hybrid handshake and the post-quantum ratchet that `navia-ratchet`'s own tests replay (navia, not nyx-android; the column below is the navia commit, release 5.0.0) | `2b0fdfd` | `c30b02f242fa7b19fa9dcae1f70063f50b0519c45877b6513c3b130a3f5367d0` |
| `recovery_phrase_fixture.json` | `app/src/test/resources/recovery_phrase_fixture.json`: the 12-word recovery phrases, their Argon2id keys and the refused texts of nyx-android's `RecoveryPhraseTest`; the BIP-39 English list it names is `Packages/NyxKit/Sources/FeatureBackup/Resources/Wordlist/bip39_english.txt`, a byte copy of `app/src/main/res/raw/bip39_english.txt` (sha256 `2f5eed53a4727b4bf8880d8f3f199efc90e58503646d9ff8eff3a2ed3b24dbda`, MIT, from `bitcoin/bips`) | `916f7ebe` | `3b4ecd4d43125c444d2ae45e784475dc6ea07167b5728b7e9803062199ecb6a3` |
| `room_38.json` | `app/schemas/com.nyx.nyxchat.data.local.database.AppDatabase/38.json`: Room's export of `AppDatabase` at schema version 38, byte for byte; the schema nyx-ios mirrors, with the exceptions `SchemaParityTests` lists. When nyx-android raises its version, copy the new export here and raise `AppDatabaseSchema.androidVersion` with it, or an iPhone refuses every backup and transfer made on Android | `515b95a5` | `1476077320561e40c8358606b362b2f1bb001a601862d8912077fcc19266aa30` |
| `sniff_fixture.json` | `app/src/test/resources/sniff_fixture.json` | `f0c810e` | `b9d95c2a087958fdd3b476314ee56a693684ea567845bbab25499de0e7ae59e7` |
| `sync_v1.json` | navia: `rust/navia-core/tests/fixtures/sync_v1.json` at release 6.9.0, with the `left` item added ahead of `snapshot` as nyx-android has it, the bodies of the multi-device types (`devices`, `spare`, `link`, `link-accept`, `sync`, `dl`; navia, not nyx-android; the column below is the navia commit); the `device_keys_mailbox` block is byte for byte from nyx-android's copy at 79fb00a1 | `e3ef119` | `dc794cae4cb8495ec1edf62988f42955f3f08b38d97e71892236a776938acb86` |
| `sync_state_v1.json` | `app/src/test/resources/sync_state_v1.json`: the sync items and members 1.0.3 added beside `sync_v1.json` | `ecface2c` | `58ea577f2b7aa8347978efbc63b1be082329d45df9e0ad6bb19280a7dbc367ac` |
| `whistle_erase_fixture.json` | `app/src/test/resources/whistle_erase_fixture.json`, a byte copy of the organisation gateway's `docs/fixtures/whistle-erase.json` (the gateway, not nyx-android; the column below is the nyx-android commit) | `dab7f7f5` | `d618db6197ddf305848f7c80cddc3fd035c27c23d671a0621e57f060fadf28da` |

## Produced by nyx-android's code

`scripts/fixtures/transport/generate.sh` writes these: it compiles nyx-android's transport sources
and the sources of a reply's body (`ReplyTo`, `ReplyToCodec`, `JsonText`, `LinkPreview`, `LinkPreviewCodec`) with
`scripts/fixtures/transport/TransportFixtures.kt`, which holds the inputs, and runs them on
JDK 17 (Corretto 17.0.8.1, the JDK nyx-android's CI runs its unit tests on) against Android's own
org.json from `android-all-instrumented-15-robolectric-13954326-i7.jar`, the Android 15 build
Robolectric 4.16 runs nyx-android's unit tests on. `generate.sh --check` exits 1 when a fixture
would change, after a change to nyx-android or to the inputs, or when a fixture no longer matches
the sha256 of its row. The generator refuses a nyx-android tree that is not at the commit it pins.
`reply_to_fixture.json` holds a reply to a text, a reply to an attachment, a long text cut where
Android cuts it, unicode, a missing field and the malformed bodies Android rejects, and
`NyxProtocolTests` reads it, with no oracle of Swift's own.
`link_preview_fixture.json` holds the `link_preview` object as Android writes it and reads it: the URLs it may name, the
wire object of each preview, what the receiver keeps or drops (a thumbnail in every spelling the JDK's basic
decoder takes or refuses, a URL that is not in the text byte for byte, bidi and format characters), what the
database keeps, and the body a preview travels in with the budget it is held to. `NyxProtocolTests` and
`NyxDomainTests` read it.
`body_whistle_accept.json` is the body of the organisation's accept of a whistle, written the way the
unit test builds it, compact with `/` unescaped; `NyxProtocolTests` reads it.

| File | Produced by (nyx-android code) | nyx-android commit | sha256 |
|---|---|---|---|
| `org_json_fixture.json` | `org.json` `JSONObject`, `JSONArray`, `JSONTokener`; `Double.toString`, `JSONObject.numberToString` | `d998d31` | `14bf372b66eb07541155c3d51bed76568aedbb623ae9a295247d430d501280f4` |
| `mediator_envelope_fixture.json` | `data/websocket/MediatorEnvelope.kt` | `d998d31` | `f547014e5f59344b1d7534ee810c6566c35181336daeb42c6e83843f2ef057b8` |
| `inbound_message_json_fixture.json` | `data/websocket/InboundMessageJson.kt`, `domain/model/InboundBodySize.kt` | `fd6a19a` | `81a47a90a232994b79cab1f1c1ceb20e31e39dac03c3e0f63c2c8a754e255b2c` |
| `mediator_direct_frame_fixture.json` | `data/websocket/control/MediatorDirectFrame.kt` (the hello and `min_client` included) | `fd6a19a` | `8b56bb945a9958b52114c77e1668a0e4d533590c4f6fef2921413eb4ec05206c` |
| `mediator_plaintext_fixture.json` | `WebSocketManager.createAuthMessage` (with the platform and build of this app in place of Android's) and `buildAck`, `MediatorAuthAdvertiser.membersOf`, `MediatorControlClient.pack`, copied into `TransportFixtures.kt` with a check against the source | `7986297` | `469dac2fdf5d8ed8f8c6d6ae63e85855874cfff21af790a68080f2ac46128037` |
| `reply_to_fixture.json` | `domain/model/ReplyTo.kt`, `domain/model/ReplyToCodec.kt`, `domain/model/JsonText.kt` | `d998d31` | `3fac3ddbd323bbbe86ac4570bfb4edfd47597f9f1aa0ab07ed347033af42474b` |
| `link_preview_fixture.json` | `domain/model/LinkPreview.kt`, `domain/model/LinkPreviewCodec.kt`, `domain/model/ReplyToCodec.kt` (the body with a preview), `domain/model/MessageText.kt` (its budget) | `d998d31` | `2eaa645cf4f092232b7a81fb926a2c2c762b89145bf1bb8291af77aa8ecb9850` |
| `wire_limits_fixture.json` | `domain/websocket/model/FrameTooLargeException.kt`, `data/navia/WireLimits.kt`, okio `utf8Size` | `d998d31` | `c9f69e33505ebb7813edcc338f84aed62d54374187ba9682c849211fbb848535` |
| `body_whistle_accept.json` | `data/repository/WhistleRepositoryImplTest.kt`: the body of `acceptJson(autoReply = AUTO_REPLY, attachments = true)`, built in `TransportFixtures.kt` from a copy of the builder | `d998d31` | `38651c5f24e6716976d9afdeca23a103be44daf2d46ec4cd0f92db887ec315d9` |

## Produced by nyx-android's transfer code

`scripts/fixtures/transfer/generate.sh` writes this one: it compiles nyx-android's device-to-device
transfer sources (`data/transfer/PairingCrypto.kt`, `TransferQrPayload.kt`, `TransferFraming.kt`,
`AddressPolicy.kt`, `TransferStreams.kt`, `TransferServer.kt` and `TransferClient.kt`, and
`domain/transfer/TransferState.kt` and `TransferTiming.kt`) with
`scripts/fixtures/transfer/TransferFixtures.kt`, which holds the inputs, and runs them on JDK 17
(Corretto 17.0.8.1) against Tink 1.23.0 (X25519 and HKDF), gson 2.13.2 (the strict reader of the QR
text) and Android's own org.json from `android-all-instrumented-15-robolectric-13954326-i7.jar`.
The Kotlin compiler is the `kotlin-compiler-embeddable` 2.2.10 of the Gradle cache. Nothing is
copied out of the sources: every value is what the code answers for keys and secrets the generator
fixes. The generator refuses a nyx-android tree that is dirty or not at the commit it pins, and
`generate.sh --check` exits 1 when the fixture would change and 2 when it cannot run or this row
no longer holds the file's sha256.

| File | Produced by (nyx-android code) | nyx-android commit | sha256 |
|---|---|---|---|
| `transfer_fixture.json` | `data/transfer/PairingCrypto.kt`, `TransferQrPayload.kt`, `TransferFraming.kt`, `AddressPolicy.kt`, the constants of `TransferServer.kt`, `TransferClient.kt` and `domain/transfer/TransferTiming.kt` | `1c941a7` | `40f715fc5ee2e5018ee0eabab04d44f937d2d7af8c73aa0d291d771ed3f088d2` |

## The backup archive

`scripts/fixtures/backup/generate.sh` writes `backup_archive_fixture.json` the way the transport
script writes its fixtures: it compiles nyx-android's own archive sources (`ArchiveHeader`,
`ArchiveWriter`, `ArchiveReader`, `RowCodec`, `ExportScope`, `BackupPrefs`, `RestoreMarker`,
`Argon2Params`, `RecoveryPhrase`, `backupFileName`, `ThemeMode` and `PrivacyLevel`) with
`scripts/fixtures/backup/BackupFixtures.kt`, which holds the inputs, and runs them on JDK 17 against
Tink's own `AesGcmHkdfStreaming` (tink-android 1.23.0, the version nyx-android builds with) and
Android's own org.json (the
`android-all-instrumented-15-robolectric-13954326-i7.jar` of the transport fixtures, plus
Robolectric 4.16's sandbox jar, which names an interface the instrumented framework classes
implement). The pieces that differ from a plain run:

- Tink draws the salt of a stream at random. The generator swaps the thread-local `SecureRandom`
  Tink draws from for a scripted one, so each stream's salt and nonce prefix are fixed, the bytes
  are the same on every run, and the Swift writer is held to Tink's exact output, not only to a
  round trip.
- `android.util.Base64` cannot initialise outside Robolectric's sandbox, so `stubs/Base64.kt`
  stands in for it with `java.util.Base64`, which writes and reads the same text for what the rows
  hold. The Swift decoder follows Android's lenient one, not this stub: its cases are in
  `AndroidBase64Tests`.
- `UserPreferences`, `ThemeModeStore`, `AccountDao`, `AccountEntity`, `RoomDatabase`,
  `SimpleSQLiteQuery`, `ConversationMapper`, `MediatorRouteStore` and `Logger` need a keystore or Room, so `stubs/` holds the few
  members the archive code calls. `ExportScope` itself is the real class, so the vectors of `scope`
  come from its code.
- The private code of `BackupCrypto`, `BackupExporter` and `NaviaManager` is copied into
  `BackupFixtures.kt`, and the run fails when the nyx-android source no longer holds the lines a
  copy was taken from.
- The Argon2id step is Navia's, which has no JVM build: the passphrase is the first recovery phrase
  of nyx-android's `recovery_phrase_fixture.json` (the one for 128 zero bits), which `RecoveryPhrase`
  builds from its entropy, and the key is the one that file holds for it. The Swift tests derive the
  same key through `NaviaArgon2Kdf`. The passphrase archive's header carries the cost of that
  file, 64 MiB, 3 passes and 1 lane: the floor of nyx-android's reader (`MIN_MEMORY_KIB`) and of
  iOS's, not the 128 MiB a normal writer writes. `headers` holds both costs of the writer, as
  `BackupCrypto` sets them: `passphrase_writer_cost` at 128 MiB and `passphrase_low_ram_cost` at
  64 MiB.
- Kotlin reflection 1.6.10 is on the generators' classpath, the transport script's too, as the
  Gradle cache holds no 2.2.10.

`ios_archive_fixture.bin` is not Kotlin's output. `BackupArchiveFixtureTests` writes it from the
`ios_archive` section with the Swift archive code and the section's fixed salts, and
`generate.sh --check` opens it with nyx-android's `ArchiveHeader`, Tink and `ArchiveReader` and
holds its records to the section's. The section also carries the sha256 of the archive Tink writes
for the same records and salts, which the Swift test compares its bytes to, so the file is
Tink's output byte for byte.

Nothing in `backup_archive_fixture.json` is edited by hand: it is regenerated by `generate.sh` against nyx-android's `e2e/integration` at the commit below (2026-12-12), which brings the device tables, `group_calls` and the new `spares_in`, `spares_out` and `sync_outbox` exclusions. `scope` holds `ExportScope`'s own tables,
conditions and answers at the commit below, and `restore` holds the rows records `RowCodec` writes
for a database a restore can take (a direct chat and a group, a mailbox in each state, a moved group
member, leaves with and without a delay, activation codes), which `AndroidArchiveTests` restores and
writes back, plus the `pay_tokens` record of an older build that no scope names.

| File | Produced by (nyx-android code) | nyx-android commit | sha256 |
|---|---|---|---|
| `backup_archive_fixture.json` | `data/backup/ArchiveHeader.kt`, `ArchiveWriter.kt`, `ArchiveReader.kt`, `RowCodec.kt`, `ExportScope.kt`, `BackupPrefs.kt`, `RestoreMarker.kt`, `BackupCrypto.kt` (copied), `domain/backup/RecoveryPhrase.kt` (the phrase), `domain/backup/BackupStreams.kt` (`backupFileName`), `domain/model/ThemeMode.kt`, `domain/tor/model/PrivacyLevel.kt`, Tink `AesGcmHkdfStreaming` | `8e4ed6c1` | `822d8fa4897e7a65c1f2e2b3a460dbec513db11f72840136b865cfef7b559edf` |
| `ios_archive_fixture.bin` | written by the Swift test `BackupArchiveFixtureTests`, read back with `data/backup/ArchiveHeader.kt`, `ArchiveReader.kt` and Tink | `8e4ed6c1` | `5537a09947c09a5e2d0900a3c349f2dad5cf2b7433a318ad9be608ba5d74ea25` |

## `calls/`

The mediator's own JSON fixtures of the call control plane (nyx-android's `docs/protocols/calls.md`, "Mediator control plane"), byte-for-byte copies of
`navia-server/tests/fixtures/calls/*.json` at navia-server commit `f0d7926` (branch `feat/side-channels`),
which carry the navia token vector as `auth` and name no `sender`; `call-auth.json`, `call-auth-clear.json`
and `advertise-call-auth.json` are new there and pin the `call-auth` body and the AUTH's `call_auth` member.
The Swift tests of `NyxCallProtocol` build each frame and compare its members with them; never edit one
by hand.

Earlier copies of `call-relay-plain.json` and `call-relay-ring.json` here were edited by hand to the new
shape before the server's files had it; the server's files at the commit above are what they are
copied from now, and they came out byte-identical to those edits. `mediator_direct_frame_fixture.json`
and `mediator_plaintext_fixture.json` (rows above) were also edited by hand in the same change (the
forward-hint frames removed, the sha256 of each row recomputed), with the inputs in
`TransportFixtures.kt` edited to match: the nyx-android commits in their rows pin code that still has
the forward hint, so `generate.sh` cannot run against them and `--check` does not vouch for those two
files. Their call members are checked against the mediator fixtures in this directory instead.

## `prekey/`

The mediator's own JSON fixtures of the invite-key directory (navia's `docs/protocol.md`), byte-for-byte
copies of `navia-server/tests/fixtures/prekey/*.json` at navia-server commit `96c9916`. The Swift tests of
`PrekeyExchange` read each frame as the mediator writes it; never edit one by hand.

## `slot/`

The mediator's own JSON fixtures of the one-time invite slots, byte-for-byte copies of
`navia-server/tests/fixtures/slot/*.json`; `slot-put-open.json`, `slot-get.json` and `slot-get-reply.json` at
navia-server commit `8d83bc7`. `SlotExchangeTests` builds and reads them; never edit one by hand.

`account_close_fixture.json` and `account_close_last_fixture.json` are byte-for-byte copies of navia-server's `tests/fixtures/account/account-close.json` and `account-close-last.json` (origin/main), the frames of the `account-close` delete; `MediatorAccountCloseTests` builds them.

`group-calls-vectors.json` is a byte-for-byte copy of nyx-android's `docs/protocols/group-calls-vectors.json` at `8bde7b2de` (fix/gcall-hardening-2): the call secret derivations, the group call key wire (`docs/protocols/group-calls.md`, "Key wire"): a fixed key and call id, the raw bytes the frame cryptor is given and the JSON of the `key` message, and under `data_channel` the `dc_key` of the vector secret with one 2048-byte packet of a fixed nonce, pids and body (`docs/protocols/group-calls.md`, "Data channel"). sha256 `b4db72338cc52fa29107183af2719b59126ecceafcd5a56cf2c02e276491222c`. `ratchet_salt_hex` is unused.
