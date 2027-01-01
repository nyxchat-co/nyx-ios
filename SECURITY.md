# Security

## Reporting a vulnerability

Send reports to **security@nyxchat.co**. Do not open a public issue for a security problem.

This address takes reports for all of Nyx: navia, navia-didcomm, the Android and iOS apps, the
mediator, the organisation gateway and the website.

Please include:

- what is affected (repository and commit, or app version and platform);
- what an attacker gains;
- steps or a proof of concept that reproduce it;
- whether anyone else knows.

If the report contains sensitive details and you want to encrypt it, say so in a first message
without the details and we will agree on a channel.

### What to expect

- An acknowledgement within 3 working days.
- A first assessment within 10 working days: whether we can reproduce it and how severe we
  think it is.
- Updates as the fix progresses, and a note when it ships.
- Credit in the release notes and the advisory, under the name you choose, unless you prefer
  none.

We ask for up to 90 days before public disclosure, less if a fix ships sooner. If we need
longer we will say why and agree a date with you. If a problem is being exploited, we will
publish as soon as users can protect themselves.

There is no paid bounty programme at present.

The policy is also published at <https://nyxchat.co/en/disclosure/>, and the machine-readable contact is at <https://nyxchat.co/.well-known/security.txt>.

### In scope

- Breaks of confidentiality, integrity or authentication of messages, attachments, calls or
  whistles.
- Anything that links a whistle to a user's main account, device or network address.
- Ways for the mediator or the organisation gateway to learn more than the whitepaper says
  they can.
- Bypasses of the app lock, the duress PIN, hidden chats or backup encryption.
- Memory-safety and parsing bugs in navia, navia-didcomm and the apps that are reachable from
  the network or from a peer.
- Remote code execution, authentication bypass or data exposure on Nyx servers.
- Errors in the whitepaper or the protocol specification that overstate a protection.

### Out of scope

- Attacks that need a rooted, jailbroken or already-unlocked device, beyond what the
  whitepaper states about them.
- The limits the whitepaper already lists (for example metadata visible to the mediator,
  cooperative deletion, no post-quantum authentication), unless you show they are worse than
  described.
- Denial of service by volume, spam, and social engineering of staff or users.
- Findings in third-party services (push providers, the Tor network, app stores). Report those
  upstream; tell us too if Nyx uses them unsafely.
- Missing hardening headers or best-practice notes with no demonstrated impact.

### Rules for researchers

- Test with accounts and devices that are yours. Do not read, change or delete other people's
  data.
- Do not send whistles to real organisations for testing. Do not attempt to identify a source.
- Do not degrade the service: no load tests, no flooding of the mediator, the relay or the
  onion service.
- If you reach data that is not yours, stop, do not keep it, and tell us.
- Give us the time above before you publish.

If you follow these rules in good faith, we consider your research authorised, we will not
bring or support legal action against you for it, and we will say so if a third party does.

**No independent audit has taken place yet.** An external review of the cryptography is planned. Its report will be linked here when it exists.


How the iOS app protects its data, and where the protection ends. The protocol-level model (the ratchet,
sealed sender, post-quantum handshake, whistles) is the same as on Android and is described in `nyx-android`'s
`SECURITY.md`. This page covers what is specific to iOS.

## Keys

- **The vault.** `Application Support/vault/nyx_keyvault.bin` holds two 32-byte secrets: the SQLCipher passphrase and
  the Navia seed. Both are wrapped under a key-encryption key (KEK) derived from the PIN. The file layout is
  Android's `KeyVault` without its biometric block. The vault is also the PIN verifier: a PIN is right when its KEK
  opens the PIN block (AES-256-GCM, the tag is the only judge). The stored PIN record is just a marker.
- **The KEK.** `Argon2id(NFKC(PIN), salt)` with 64 MiB and 3 passes on every device, read from the vault header, gives
  `a`. A PIN is exactly six digits and the salt is in the vault header, so the Argon2 output of all 10^6 PINs can be
  computed anywhere and neither the length nor the cost protects them. What does is one Secure Enclave key agreement
  per guess: `h = HMAC-SHA256(ECDH(sk, P(a)), "nyx-pin-se/v1")`, with `sk` a P-256 key made in the Secure Enclave
  (this device only, while unlocked, no prompt) and `P(a)` a curve point hashed from `a` whose discrete log nobody
  knows. `a || h` goes through HKDF-SHA256. No key is ever in the app's memory, and an attacker who copies the vault
  file cannot search the PINs; the search needs this device. Code running as the app on the unlocked device can still
  ask the key a million times; the lockout does not stop that.
- **Duress.** The vault always holds a third block for a duress PIN. One check derives both KEKs and tries both
  blocks, so the work is the same whether or not a duress PIN is set. A duress PIN destroys the vault before anything
  else can run.
- **Wiping.** Keys live in memory as `SecretBytes` from unlock to the close of the session and are zeroed on every
  path. `KeyGate.close()` closes the database, which wipes its passphrase. Swift `String` and CryptoKit
  `SymmetricKey` copies of a PIN or key cannot be wiped, and the code says so where it matters.
- **A damaged or foreign file.** A database that this build cannot read, that is damaged, or that is missing or
  empty on a phone that was set up is never deleted or replaced. The PIN is refused a session, the key is wiped
  again, and the login says why. Damage that a query meets in an open session fails that query and is told
  once per process; the session goes on with the pages that are intact, so a backup or a call is never cut. A
  message whose handlers meet damage is not acknowledged, keeps its attempts, and is left until the next start.
- **Biometrics.** A separate Keychain item (`WhenPasscodeSetThisDeviceOnly`, bound to the current biometric set)
  releases the vault keys; changing the enrolled biometrics invalidates it, and the PIN still works.

## PIN attempts

Every five wrong PINs start a lockout of 1 minute, then 5 minutes, 30 minutes, 1 hour and 24 hours each time
after. The lockout runs on a monotonic clock, so changing the date does not shorten it; a reboot restarts it at
full length. An attempt is written to the Keychain before the PIN is checked, so killing the process cannot save one.
A vault that cannot be checked (a lost PIN key, a damaged file) denies the unlock without counting an attempt.

## Database

GRDB on SQLCipher 4.20.0 (both vendored). The 32-byte passphrase is random, so each connection is keyed in raw-key
mode and skips SQLCipher's PBKDF2. The database refuses a connection whose SQLite is not SQLCipher, and an empty
passphrase. Locking closes the pool and wipes the passphrase; a query made while locked fails with
`NyxDatabaseError.closed`.

## Network

The mediator host is pinned to the four Let's Encrypt root keys (roots only, never an intermediate), twice: through
App Transport Security `NSPinnedDomains`, and in the session delegate, which keeps the system's chain and hostname
checks and then requires a pinned key in the chain. Pinning is on in every build, debug included. The WebSocket
refuses a non-`wss` URL or a host without pins before dialling. Whistles go over Tor; the build writes ATS
exceptions only for the mediator's onion hosts.

## Hostile peers

A pin counter more than 24 hours ahead of the receiver's clock is dropped, so a peer cannot trap the local pin or
unpin with a huge counter. A call-lane frame without an integer `age_ms` is stale and never rings. An ICE-servers
grant is accepted only with `ice_transport_policy` set to `relay`, and every call candidate that is not a relay is
removed, so a call never shows a peer the phone's address.

## Linked devices

An account runs on one main device and at most four linked devices. Each device has its own DIDs,
ratchet sessions and keys, and no key is copied between them.

- **History.** A linked device takes the message history from the main device straight over the local
  network, never over a server. The code a camera would read comes over the pair of the two devices,
  so no digits are compared.
- **Copies the main device keeps.** A received message that a sender did not send to a linked device,
  and what another linked device did, wait in the main device's encrypted database until they have
  left for that device, for at most 30 days. Deleting or expiring the message removes the copy.
- **A removed device.** It is told to erase itself, and the main device closes its DIDs at the mediator
  with closings the device signed for each of them while it was linked. Contacts learn of the removal
  behind your next message to them, so that it sends them no notification. Said to be lost or stolen,
  a device is closed and every contact told without waiting for that message. At Maximum its chats on
  mailboxes are closed only then, because the mediator can tell from it that they belong to one person,
  and the account of a device linked at that level stays open there until the level is lowered.

## Calls

- **A declined call.** A decline is not told to the caller or to a group. The server that carries the
  connection may still infer it from when the phone goes offline.
- **The account's other devices.** At the Standard level a decline, or a group call joined, is told to
  the account's other devices so that they stop ringing. The mediator can then tell that a call was
  declined on an account with several devices.

## A linked device in the maximum anonymity mode

It writes in a chat only once it has a DID of its own there, and a further 2 to 8 hours after the main device's list
first names that DID. It then writes first only on a connection the app makes at a time it drew itself, or on the one
that opening the chat makes, and nothing leaves from that DID before, an answer to a wake included. Nor does anything
of a call: until then a call of that chat rings on the main device only, and none is started or answered here. A
connection that is still up when those hours end, as that of an open chat is, is hung up and made again at a time the
app draws itself, unless a call or a transfer uses it. With the level lowered, a chat whose new DID the list does not
name yet still shows that it is being set up.
It makes one by itself only for chats made after it was linked, one at a time with waits between them, and not soon
after the link of the two devices was up; while one waits for that, the app leaves the link alone for up to three
sessions. A device linked below Maximum, whose link to the main device runs on the main connection, makes none. The
main device is told of a new one 3 to 24 hours after it was made, on a connection of that link that the app makes at a
time it drew itself, and hears of the next one 6 to 18 hours later at the earliest. A report that has waited 3 to 5
days longer goes on the next connection of the link, whatever made it. Every such report is filled to one size; a
group of more than eight members still takes several.

The person can ask for one chat that does not work there yet, where the link to the main device is a
mailbox and the main device keeps the report of a chat it has not moved yet. The app says first what it
costs: the DID is made, reported and answered one right after another, so the mediator can tell that
the chats asked for belong to one person, and probably those the device set up by itself. The report
of such a chat is filled to the same size and waits for none of the times above. The protocol is
described in `nyx-android`'s `docs/protocols/mailboxes.md`.

## Extensions

The notification service extension is key-free by construction: it links no Navia, database or vault code, and can
open only the push payload with a device push key. The share extension stages files under `.complete` file
protection, so a share made while the phone is locked is unreadable until the first unlock.

Known limit: the extension cannot read the database, so it cannot see that a chat is muted for a time. A message wake
for such a chat still shows the generic "New message" with sound (an always-muted chat advertises no wake, so none
arrives). A per-DID tag in the push would let the mediator and Apple tell the chats apart, so the limit stays.

## Animated images

An animated GIF, WebP or PNG is decoded by ImageIO in the app's own process (`CGAnimateImageDataWithBlock`), where
Android decodes every frame in an isolated process. iOS gives an app no helper process, and a still goes through
the hardened decoder, which an animation cannot use.

Before ImageIO plays one, `AnimatedImageSanitizer` has rewritten its structure and refused a malformed one, and
`AnimationImageIOCheck` makes ImageIO agree with it: the image source gets the sanitiser's type as a hint and must
report that type, its canvas must be the sanitiser's, and it may hold at most 2 048 frames. A canvas over 4 MP is not
played, only its first frame is shown, capped. What remains is a flaw in ImageIO's own GIF, WebP or PNG decoder that
is reached with bytes whose structure passed the sanitiser. A memory-safe decoder (a pure Swift GIF decoder first)
would close it; it is not built.

## Integrity checks

`JailbreakDetector` and `AppIntegrityChecker` warn; they do not block. They are best effort and a determined
attacker on a jailbroken device defeats them. There is no signing-team check yet because there is no team.
Acceptance is per finding, and a tool inside the app or a debugger is asked about again at every start.

## Not protected

- Content on a device that is unlocked and in the attacker's hands, or a jailbroken device with the app running.
- Metadata the mediator, the push provider and the Tor network see; see the Android document.
- Backups made by the user are encrypted with a recovery phrase; the phrase is the user's to keep.
- Real-device checks of the Keychain access control, the vault's file protection and the unlock time on the oldest
  supported iPhone have not been run: the simulator cannot make them.
