# Architecture

The app is a thin Xcode target over three Swift packages. Nothing but the composition root knows every module.

## Targets

- **Nyx** (`com.nyx.nyxchat`): the SwiftUI app. It links the `NyxAppCore` product and nothing else.
- **NyxNotificationService** (`com.nyx.nyxchat.NotificationService`): opens a push wake and shows its text. It links
  only `NyxPushCore` and `NyxL10n`, so it never links Navia, the database or the session keys. `NSEKeyFreeTests`
  pins that.
- **NyxShareExtension** (`com.nyx.nyxchat.ShareExtension`): takes images, video, files, text and a link from
  another app and stages them in the app group, under file protection `.complete`, for the app to send after the PIN.

The app and the extensions share the app group `group.com.nyx.nyxchat` and a Keychain access group. The app lists
its private group first and the shared one second; the extensions list only the shared one.

## Packages

| Package | Builds on | Holds |
|---|---|---|
| `NyxCore` | no dependencies | Platform-neutral base: `NyxFoundation`, `NyxProtocol`, `NyxBlobCrypto`, `NyxArchiveFormat`, `NyxOnion`, `NyxCallProtocol`, `NyxTransferProtocol` |
| `NyxLogic` | NyxCore | `NyxDomain` (entities, ports, use cases), `NyxL10n` (strings), `NyxPushCore` (the wake path), `NyxShareCore` (the share inbox), `NyxCallCore` (the call state machine) |
| `NyxKit` | both, plus Navia and GRDB | Everything that needs iOS: storage, transport, features and the composition root |

NyxCore and NyxLogic import nothing iOS-only, so they build and test on macOS.

## NyxKit modules

- **Keys and storage:** `NyxSecurity` (PIN, vault, Keychain, Secure Enclave, biometrics, integrity checks),
  `NyxPersistence` (GRDB on SQLCipher), `NyxNavia` (the Navia bridge).
- **Transport:** `NyxNetwork` (the mediator WebSocket, pinning, the inbound journal), `NyxData` (repositories),
  `NyxAttachments`, `NyxPush`, `NyxBackup`, `NyxDeviceTransfer`, `NyxTor` (the Tor transport of whistles; the only
  module that links navia-tor and go-pt), `NyxWhistle`, `NyxWake` (the mailbox wake log, read over Tor, and the
  scheduler that dials mailboxes), `NyxPay` (the wallet of blinded payment tokens, its issuer and funder), `NyxCall`
  (WebRTC, CallKit and PushKit).
- **UI:** `NyxDesignSystem` and the features `FeatureOnboarding`, `FeatureLock`, `FeatureChats`, `FeatureChat`,
  `FeatureContacts`, `FeatureGroups`, `FeatureWhistles`, `FeatureSettings`, `FeatureCamera`,
  `FeatureAttachmentViewer`, `FeatureBackup`. A feature depends on `NyxDomain`, `NyxDesignSystem` and `NyxL10n`
  only, never on storage or transport.
- **Composition root:** `NyxAppCore` wires every module, builds the dependency graph and the navigation shell.

## Layers

Screens talk to view models; view models call use cases in `NyxDomain`; use cases use ports (protocols) that
`NyxData`, `NyxNavia`, `NyxSecurity` and the others implement. Port names and use cases mirror Android, which is
what makes [parity.md](docs/parity.md) a one-to-one table.

## A message

1. The mediator WebSocket (`NyxNetwork`) delivers a frame. The inbound journal records its id for dedupe and replay.
2. `NyxNavia` unpacks the DIDComm envelope with Navia and runs the ratchet. `NyxData` stores the message in the
   encrypted database and updates the conversation.
3. Observation streams from GRDB (`ObservationRegistry`) feed the view models, which feed SwiftUI.
4. Sending goes the other way: an outbox row, Navia packs and ratchets, the socket sends a forward, and a failed
   send stays visible with a retry.

The ratchet, the sealed-sender envelope, groups, whistles, attachments and the mediator control frames are the same
protocols as on Android; see the [protocol specification](https://github.com/nyxchat-co/navia/blob/main/docs/protocol.md) in the navia repository and the protocol notes in the `nyx-android` repository (`docs/protocols`).

## Push

A wake arrives as an APNs alert with `mutable-content: 1`, a neutral text and a sealed payload. The extension opens
the payload with a device push key and shows the kinds it carries in the app's language. Both device push keys are
Keychain items of the service `com.nyx.nyxchat.push` in the shared group, readable after first unlock. The push
state is a JSON file in the app group container, without key material, excluded from backups and shared under a file
lock. A ring for a call arrives as a PushKit VoIP push registered as `apns-voip`, also where notifications are not
allowed: then it is the only registration, and it is sent after the `apns` one was taken off. Two things follow there:
the mediator sends such a registration no cancel wake, so a call the caller cancelled rings to its deadline, and a
mailbox with `apns-voip` alone lets the mediator infer that notifications are refused.

## Calls

`NyxCallCore` holds the state machine (events in, effects out), `NyxCall` runs it: `CallController` feeds events and
runs effects, `MediatorCallSignaling` sends the call frames over the mediator's control plane, `WebRtcMediaEngine`
drives LiveKit's build of libwebrtc (VP8 only for video, relay-only ICE) and `CallKitSystem` shows the system call
surface. An ICE-servers grant is refused unless its transport policy is `relay`, and a call-lane frame without an
integer `age_ms` counts as stale, so it is a missed call and does not ring. A call never changes the privacy level;
it asks for its own IP warning before any TURN request. Only `NyxCall` and `NyxGroupCall` link LiveKitWebRTC; group calls run on the LiveKit Swift SDK, which pins the same libwebrtc build. The protocol is section 11 of the protocol specification, with app detail in `nyx-android`'s `docs/protocols/calls.md`. Group call keys travel on the SFU's data channel as fixed 2048-byte AES-GCM packets under a key derived from the call secret, covers included, with a ratchet message inside; a participant is shown and given keys only after such a message opened in the ratchet session of the seat its pid tags (`GroupCallKeys`, `GroupCallKeyPlan`). A member's main device sits under the member's root DID in the group and every other device under its own device DID, which only the member's signed list names (`GroupCallSeats`, `DeviceGroupCallSeats`); what a ratchet session made by such a key owes its pair waits until after the call (`RatchetService.releaseHeld`). Every device starts and joins calls; a linked one has the members told of it before its start leaves (`Introductions.tellMembers`), and `GroupCallManager` holds its longer wait for a member whose app is too old to hear it. Its join and peeks use a Tor circuit of their own per room (`nyx-gcall-<room>`). The protocol text is `nyx-android`'s `docs/protocols/group-calls.md`. `group_calls` keeps when this device last got into each call's room (`joined_at`), which with the start and the end makes the call's row in the group's thread.

## Strings and design

Every string comes from the Android string resources, in 13 languages, through a generator, and the design tokens
come from the Android theme the same way. See [DEVELOPMENT.md](DEVELOPMENT.md).
