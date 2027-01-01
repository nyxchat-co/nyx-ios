import Foundation

/// The app's constants, grouped as nyx-android's `AppConstants`
/// groups them, with the same values.
///
/// Names are the Android ones in lowerCamelCase. A time is a `Duration` and drops the unit
/// suffix (`APP_LOCK_TIMEOUT_MS` is `appLockTimeout`). Constants only Android uses (Keystore
/// aliases, root detection, APK signature checks, the body size of the OkHttp logging
/// interceptor) and those nothing reads are not here; `docs/parity.md` lists them. A few socket
/// constants Android keeps in the classes that use them (`WebSocketManager`, `NetworkModule`)
/// are here too, with the class named.
public enum AppConstants {
  /// The PIN, the app lock and the PIN lockouts.
  public enum Security {
    /// The number of digits in a PIN.
    public static let pinLength = 6

    /// The number of wrong PINs that starts a lockout.
    public static let maxPinAttempts = 5

    /// How long the app may sit in the background before it locks and asks for the PIN again,
    /// unless the user picked another timeout in Settings.
    ///
    /// 60 seconds is short enough that a phone left on a table, handed over at a border, or
    /// grabbed while unattended does not stay unlocked, and long enough that the round trip of
    /// switching to the camera, copying a code and coming back is not punished.
    public static let appLockTimeout: Duration = .seconds(60)

    /// The longest the app lock's deadline timer waits before it reads the clock again, so the
    /// lock lands within this much of the deadline even when the timer's clock stopped while the
    /// device slept.
    public static let appLockDeadlineRecheck: Duration = .seconds(5)

    /// How long each lockout after `maxPinAttempts` wrong PINs lasts, by how many came before it.
    public enum LockoutDurations {
      /// The first lockout: 1 minute.
      public static let first: Duration = .seconds(60)
      /// The second lockout: 5 minutes.
      public static let second: Duration = .seconds(5 * 60)
      /// The third lockout: 30 minutes.
      public static let third: Duration = .seconds(30 * 60)
      /// The fourth lockout: 1 hour.
      public static let fourth: Duration = .seconds(60 * 60)
      /// Every later lockout: 24 hours.
      public static let final: Duration = .seconds(24 * 60 * 60)
    }
  }

  /// HTTP and certificate pinning.
  public enum Network {
    public static let connectTimeout: Duration = .seconds(30)
    public static let readTimeout: Duration = .seconds(30)
    public static let writeTimeout: Duration = .seconds(30)

    /// The pinning check warns about pins that expire within this many days.
    public static let certificateWarningDays = 30
    /// The fewest pins a pinned host should have; the pinning check warns about a host with
    /// fewer. Android names it `MAX_CERTIFICATE_PINS`.
    public static let maxCertificatePins = 2
    /// The length of a pin: `sha256/` and the 44 characters of a padded base64 SHA-256.
    public static let certificatePinLength = 51

    /// How often the app pings the mediator socket; a socket whose last ping got no pong by the
    /// next one is failed. Android sets it on its OkHttp client (`pingInterval(30, SECONDS)` in
    /// `NetworkModule`), which fails such a socket the same way.
    public static let pingInterval: Duration = .seconds(30)
  }

  /// The DIDComm mediator (navia-server) protocol.
  public enum Mediator {
    /// How long to wait for the mediator to ACK the connection AUTH before dropping the socket.
    /// Every per-DID advertise is an AUTH message too and waits as long.
    ///
    /// Deliberately longer than the 10 s the mediator contract gives other ACKs
    /// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"): the server
    /// only flushes the AUTH ACK once its Redis consumer is ready, and a cold Redis can take well
    /// over ten seconds. Timing out early here means dropping a socket that was about to work, then
    /// backing off.
    public static let authAckTimeout: Duration = .seconds(30)

    /// How long a new socket waits for the mediator's hello, the first frame it sends, before it
    /// gives the connection up and redials. The hello carries the challenge the AUTH echoes, so
    /// without it there is no AUTH to send. The mediator writes it before it reads anything, so it
    /// arrives with the first round trip; 10 s is the budget the contract gives every answer other
    /// than the AUTH's (`WebSocket.sendConfirmTimeout`).
    public static let helloTimeout: Duration = .seconds(10)

    /// The longest `retry_after_s` of a `rate_limited` NACK that a send waits out. A longer one
    /// (the mediator answers a full recipient queue and a spent daily quota with an hour) is not
    /// waited out, since the wait holds the conversation's send queue and a group's later chunks;
    /// the send ends `failed` at once and the outbox sends it again.
    public static let rateLimitHoldMax: Duration = .seconds(60)

    /// The wait for a `rate_limited` NACK that names no `retry_after_s`.
    public static let rateLimitHoldDefault: Duration = .seconds(30)

    /// How many times one send waits out a `rate_limited` NACK and tries again before it ends
    /// `failed`. A send in a chat holds that chat's send queue meanwhile, which keeps the messages
    /// in the order they were written.
    public static let rateLimitMaxHolds = 2

    /// How long after an `update_required` answer (a NACK of a forward, or a session whose
    /// `min_client` is above this build) the next send goes to the mediator anyway, as a probe. The
    /// mediator re-reads `min_client` about every 30 s, so a build it takes again is accepted by
    /// then; a probe it still refuses is NACKed again and holds the sends for another interval.
    /// Without it, a send held for the update would never reach the mediator to learn that the
    /// update is no longer asked for.
    public static let updateRequiredProbeInterval: Duration = .seconds(30)

    /// How often an open connection that is held for an update redials, so that its AUTH ACK
    /// brings the mediator's current `min_client`: a mediator that lowers it, or a build the user
    /// updated to meanwhile, ends the update screen without a restart. The connection's own
    /// session is the only place the value is read, and the redial costs one AUTH.
    public static let releaseProbeInterval: Duration = .seconds(5 * 60)

    /// How long a control request waits for the mediator's answer, its ACK, content reply or
    /// NACK, before it is reported as timed out.
    ///
    /// 10 s is what the mediator contract gives every ACK other than the AUTH's
    /// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"). It is shorter
    /// than the mediator's 20 s handler budget and its 30 s claim on a request id, so a slow
    /// request that succeeds can still be reported as timed out; a caller that sends again with a
    /// fresh id has to tolerate the request being handled twice. An answer that arrives after the
    /// wait matches nothing and is dropped.
    public static let controlReplyTimeout: Duration = .seconds(10)

    /// The most copies of a group message that are packed and written together.
    public static let groupCopyChunkSize = 8

    /// How long the mediator keeps a DID's advertised attributes after their last refresh
    /// (`docs/protocols/push.md`, "Advertise attributes and hints"). A pending direct DID that aged
    /// out of the invite TTL gets its closing advertise from each re-advertise pass until this long
    /// after; past that, nothing on the mediator still wakes it.
    public static let attributePurge: Duration = .seconds(30 * 24 * 60 * 60)

    /// How long a socket that stays authenticated waits before it re-advertises every receive
    /// DID again. The mediator ends a DID's binding 90 days after its last advertise
    /// (`navia-server` `binding_expiry`), so a socket that outlives that would stop receiving
    /// with nothing on the wire to say so; a pass a day keeps the binding far inside it, as the
    /// organisation gateway's own pass does. `readvertiseJitter` is added at random.
    public static let readvertiseInterval: Duration = .seconds(24 * 60 * 60)

    /// The most a daily re-advertise is put off by, drawn at random, so devices do not align.
    public static let readvertiseJitter: Duration = .seconds(60 * 60)

    /// How long one dial of the main socket over Tor waits for the client to be ready before it
    /// gives the attempt up and asks again after `onionTorRetry`, with Tor asked to start again.
    /// Nothing falls back to the clearnet meanwhile.
    public static let onionTorWait: Duration = .seconds(30)

    /// The pause after a dial that only waited for Tor: nothing was dialled, so no try failed and
    /// the backoff does not grow.
    public static let onionTorRetry: Duration = .seconds(1)

    /// How many dials of the main socket with Tor ready, none of which authenticated, one Tor port
    /// serves: the next one gets a new port, and with it a new circuit.
    public static let onionDialsPerPort = 2

    /// How much waiting for Tor the app says nothing about: a dropped connection usually comes
    /// back within it.
    public static let onionQuiet: Duration = .seconds(20)

    /// `onionQuiet` for the first connect of a session, which includes the start of Tor.
    public static let onionFirstQuiet: Duration = .seconds(30)

    /// How much waiting for Tor, uptime paid back, before the chats say that Tor is taking longer
    /// than usual and offer the Tor settings.
    public static let onionStalledAfter: Duration = .seconds(90)

    /// How long the main socket over Tor may be waited for, since it last authenticated, before the
    /// Standard level is offered: `onionOfferAfterFailedRound` once a full round of routes has
    /// failed, `onionOfferAfter` otherwise. Counted apart from the waiting above, which stops at
    /// `onionStalledAfter`.
    public static let onionOfferAfterFailedRound: Duration = .seconds(180)
    public static let onionOfferAfter: Duration = .seconds(300)

    /// How long after the chat list last showed the way back from Standard it shows it again.
    public static let standardReturnAgain: Duration = .seconds(24 * 60 * 60)

    /// How long the offer of Standard takes no touch after it appears: it comes unasked, over
    /// hands that are busy with something else.
    public static let standardOfferDeadTime: Duration = .seconds(1)

    /// After this many "Keep waiting" in one process the offer of Standard does not come again.
    public static let standardOfferKeeps = 2
  }

  /// Where the app is updated from, for the screens that offer an update.
  public enum Update {
    /// The App Store id of Nyx.
    public static let appStoreID = "6847590228"

    /// The app's App Store page, which iOS opens in the App Store app. Without an id it is nil,
    /// and the update screens and the update banner show without their button.
    public static var appStoreURL: URL? { appStoreURL(forID: appStoreID) }

    static func appStoreURL(forID id: String) -> URL? {
      guard !id.isEmpty else { return nil }
      var components = URLComponents()
      components.scheme = "https"
      components.host = "apps.apple.com"
      components.path = "/app/id\(id)"
      return components.url
    }
  }

  /// The public site the app links to.
  public enum Site {
    /// Every page sits under its language, as `/<language code>/<page>/`.
    public static let baseURL = "https://nyxchat.co"
  }

  /// The whistle links: one socket per whistle account to the mediator's onion service, over Tor
  /// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"). The values are
  /// nyx-android's `AppConstants.Whistle`.
  public enum Whistle {
    /// How long the mediator's hello may take after the socket opens.
    public static let helloTimeout: Duration = .seconds(60)

    /// How long the AUTH's ACK may take after the AUTH is written.
    public static let authAckTimeout: Duration = .seconds(60)

    /// How long a send waits for the mediator's answer; a send that does not hear stays queued.
    public static let sendConfirmTimeout: Duration = .seconds(45)

    /// How many times a `busy` answer resends the same open, under its id and nonce.
    public static let busyMaxResends = 2

    /// `retry_after_s` of a `busy` answer is held to this range; `busyDefaultRetry` when it names
    /// none.
    public static let busyMinRetry: Duration = .seconds(60)
    public static let busyMaxRetry: Duration = .seconds(3_600)
    public static let busyDefaultRetry: Duration = .seconds(900)

    /// How long the link of a confirmed open stays up for the organisation's accept.
    public static let acceptHold: Duration = .seconds(60)

    /// How long a close waits for the link to come up before it reports no connection.
    public static let closeWaitForLink: Duration = .seconds(60)

    /// The search for a proof of work may run this long; a phone that cannot do it by then
    /// redials.
    public static let powDeadline: Duration = .seconds(90)

    /// The most bits of proof of work the client solves; a hello that asks for more is not
    /// answered.
    public static let powMaxBits = 28

    /// A link closes after this long with no frame either way, nothing awaiting an answer, not
    /// pinned and with no hold.
    public static let linkIdleClose: Duration = .seconds(10)

    /// The redial backoff of a link that still has a reason to connect: doubled from the first to
    /// the last, spread by `redialSpread`.
    public static let redialFirst: Duration = .seconds(2)
    public static let redialMax: Duration = .seconds(60)
    public static let redialSpread = 0.25

    /// How often a waiting link asks for Tor to start again while it is wanted and the app is
    /// visible.
    public static let torStartRepeat: Duration = .seconds(30)

    /// How long a message waits for Tor before the banner offers the way to the Tor settings.
    public static let torStalledAfter: Duration = .seconds(180)

    /// The WebSocket ping interval of a link; the mediator pings every 20 s and drops a socket
    /// silent for 50 s.
    public static let pingInterval: Duration = .seconds(20)

    /// On each return to the foreground the first poll comes after a random time in this range, and
    /// each next link after a random time in the gap range.
    public static let pollFirstRange: ClosedRange<Duration> = .seconds(5)...(.seconds(45))
    public static let pollGapRange: ClosedRange<Duration> = .seconds(2)...(.seconds(20))

    /// The largest frame a link writes, in bytes (`WireLimits.ONION_MAX_FRAME_BYTES`).
    public static let maxFrameBytes = 256 * 1_024
  }

  /// The mailbox links of the maximum anonymity mode, which share the whistle links' timings but
  /// the idle close.
  /// The mediator socket's send path, liveness and inbound bookkeeping.
  public enum WebSocket {
    /// The wait before the first redial after a failed dial or a lost socket. Each later one
    /// doubles it, up to `maxReconnectDelay`, and each wait is spread 25 % either way. Android keeps it in
    /// `WebSocketManager` (`BASE_RECONNECT_DELAY_MS`).
    public static let baseReconnectDelay: Duration = .seconds(1)

    /// The longest wait between two dial attempts. Android keeps it in `WebSocketManager`
    /// (`MAX_RECONNECT_DELAY_MS`).
    public static let maxReconnectDelay: Duration = .seconds(30)

    /// The largest frame the app reads from the mediator, in bytes: 5 MiB.
    ///
    /// navia-server reads client messages of up to 4 MiB (`MAX_MESSAGE_SIZE`) and delivers a
    /// forward at up to 5/4 of the frame that carried it, so a client that caps what it reads
    /// needs at least 5/4 of the mediator's cap (navia-server `DEPLOYMENT.md`, "Clients that cap
    /// what they read"). A delivery over the cap would fail the socket on every redelivery and
    /// hold up every message queued behind it. OkHttp, on Android, caps nothing; URLSession reads
    /// 1 MiB unless told otherwise.
    public static let maxInboundFrameBytes = 5 * 1_024 * 1_024

    /// The most frames that may wait in the inbound pipeline at once, from the moment the socket
    /// reads one until the dispatch stage is done with it
    /// (nyx-android's `MAX_INBOUND_QUEUED_FRAMES`). Far above the mediator's delivery window, so
    /// only a flood reaches it: the socket then stops reading until the pipeline has drained, and
    /// the mediator waits at the other end of the connection.
    public static let maxInboundQueuedFrames = 1_024

    /// The most characters of frames that may wait in the inbound pipeline at once, counted as
    /// `maxInboundQueuedFrames` is (nyx-android's `MAX_INBOUND_QUEUED_CHARS`): UTF-16 code units,
    /// two bytes each, so 16 MiB. One largest frame and a good number of ordinary ones fit.
    public static let maxInboundQueuedChars = 8 * 1_024 * 1_024

    /// How long a user-driven send (opening a whistle, closing one, a chat message) waits for an
    /// authenticated socket before it fails.
    ///
    /// A dropped socket usually re-authenticates within about half a second, and waiting covers
    /// that gap. 10 s is a third of `Mediator.authAckTimeout`: that budget is for a mediator whose
    /// Redis is still cold, and a user looking at a spinner should not wait on it. A socket still
    /// down after 10 s is an outage, not a reconnect: a chat message goes failed for the outbox to
    /// replay on the next authenticated connection, and an open or close returns its network
    /// error for the user to retry.
    public static let sendWaitForAuth: Duration = .seconds(10)

    /// How long an action that cannot work without the mediator (a new contact, a group, a
    /// whistle, an attachment not yet on the phone) waits for an authenticated socket before it
    /// says it needs a connection. Just long enough to cover a socket that is re-authenticating;
    /// an outage is not waited out, as a queued chat message is (`sendWaitForAuth`).
    public static let networkActionGrace: Duration = .milliseconds(1_500)

    /// How long the socket must stay down before the connection strip shows, so a short drop or
    /// a redial does not flash it. The strip goes as soon as the socket is back.
    public static let connectionStripDelay: Duration = .seconds(3)

    /// How long the liveness probe waits for the mediator's ACK before the socket counts as dead
    /// and is redialled. A socket that received any frame after the probe went out is kept even
    /// without the ACK: the mediator is serving it.
    ///
    /// When the app returns to the foreground after at least `livenessProbeMinBackground` away,
    /// an ACK frame with no ids goes out on an authenticated socket. navia-server ACKs every
    /// authcrypted client frame it decodes and handles without error, and an ACK with no ids
    /// always is, so a live mediator answers it. 10 s is what the mediator contract gives every
    /// ACK other than the AUTH's (`docs/protocols/whistles.md`, "Transport: one socket over Tor per
    /// whistle"). A probe whose ACK is lost costs one redial, which is cheap next to sitting on a
    /// socket the mediator no longer serves.
    public static let livenessProbeTimeout: Duration = .seconds(10)

    /// How long a peer send (`WebSocketRepository.sendRouted` and its variants) waits for the
    /// mediator's ACK or NACK of the id of its forward.
    ///
    /// 10 s is what the mediator contract gives every ACK other than the AUTH's
    /// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"). The answer is
    /// decoded on the app's control stage, apart from queued deliveries, so a backlog of them does
    /// not hold it, though it can still wait on an unpack Navia runs for one; the mediator drops it
    /// when its reply channel is full. A send that did get through can therefore still go
    /// unconfirmed, so every sender is safe to repeat: the receiver files a copy under the message
    /// id it already has.
    public static let sendConfirmTimeout: Duration = .seconds(10)

    /// The most a frame the app writes may take on the wire, in UTF-8 bytes: the 768 KiB that
    /// `docs/protocols/attachments.md`, "Limits" gives every frame the app writes.
    ///
    /// A larger frame is refused without being written, and the socket is kept. The mediator
    /// closes the socket of a client that writes a message over its cap (navia-server
    /// `MAX_MESSAGE_SIZE`, which the protocol sets at 1 MiB, above this budget), and every frame
    /// queued behind that message is lost with the socket.
    public static let maxFrameBytes = 768 * 1_024

    /// How long the app has to have been in the background before a return to the foreground
    /// probes an authenticated socket. A shorter absence sends no probe.
    ///
    /// navia-server logs each probe against the user who sent it, so a probe on every return
    /// would tell the mediator about every app open. 45 s is just under navia-server 1.2.2's 50 s
    /// silence limit: the mediator closes a socket 50 s after the last frame it received on it,
    /// Pongs included.
    public static let livenessProbeMinBackground: Duration = .seconds(45)

    /// How long to wait after the default network last changed before acting on the change. A
    /// handover between Wi-Fi and cellular reports a burst of changes, and this collapses the
    /// burst into at most one redial.
    public static let networkChangeRedialDebounce: Duration = .seconds(1)

    /// How long the session close (a logout, or the close after the app lock) waits, once the
    /// socket is down, for the inbound message whose handlers are still running, before it
    /// closes Navia anyway.
    ///
    /// The journal row of that message is PENDING and its ACK is held back until the handlers are
    /// done, so a handler cut off by the close is run again by the replay after the next PIN.
    /// Waiting spares that rerun, and 5 s covers a handler's few store reads and writes with room
    /// to spare.
    public static let sessionCloseInboundWait: Duration = .seconds(5)

    /// How far this device's clock may be from the `Date` of the mediator's reply to the upgrade
    /// request before it is called wrong. Navia refuses a frame whose `created_time` is more than
    /// 24 hours ahead of the reader, and the mediator drops such a frame, the AUTH included,
    /// without an answer: a phone more than a day ahead gets no frame to fail the time check on.
    /// The bound sits an hour short of that day, which leaves room for the header's whole seconds
    /// and the time the upgrade took.
    public static let clockFaultSkew: Duration = .seconds(23 * 60 * 60)

    /// How far the wall clock may have moved against the monotonic one since a connection's AUTH
    /// was acknowledged before the connection's time verdicts stop counting as the frames' own. A
    /// delivery that fails Navia's time check is ACKed only when the clock was right at the AUTH,
    /// and a clock that has been set by more than this since is not: the frame is left for the
    /// mediator and the connection is redialled, which proves the clock again.
    public static let clockMovedAfterAuth: Duration = .seconds(60 * 60)

    /// How many deliveries of one frame may fail to unpack with any failure other than an
    /// unpacking error of the frame itself while the Navia store answers reads, before the app
    /// ACKs the frame anyway. The delivery that reaches this count is ACKed, and so is every
    /// later one, in case that ACK was lost.
    ///
    /// The mediator keeps 10 unACKed deliveries per consumer, reclaims them after 60 s and has no
    /// dead-letter queue, so a frame that fails the same way on every delivery would hold a slot
    /// of that window for good. A failure counts only when the store answers the probe read of
    /// `storeProbeCategory`, so a key-store outage leaves the inbox where it is. 3 gives a
    /// failure that may still clear two redeliveries to do so, and is the organisation gateway's
    /// cap too.
    public static let maxTransientUnpackAttempts = 3

    /// The Navia storage category read to tell a key-store outage from a fault of the frame when
    /// an unpack fails with anything but an unpacking error. The app keeps this category empty,
    /// so a healthy store answers the read with an empty string, and a store that is down throws.
    ///
    /// Letters, digits and `-` only, which navia's `validate_storage_category` accepts.
    public static let storeProbeCategory = "nyx-store-probe"

    /// The key the store probe reads under `storeProbeCategory`; the entry stays absent. Letters
    /// and digits only, which navia's `validate_storage_key` accepts.
    public static let storeProbeKey = "sentinel"

    /// How many frames `maxTransientUnpackAttempts` is counted for at once, one SHA-256 digest
    /// each. When the count is full, the frame recorded least recently makes room. The
    /// organisation gateway uses the same bound.
    public static let unpackAttemptsCapacity = 1_000

    /// How long a settled (`DONE` or `DEAD`) row of the inbound journal is kept before the prune
    /// deletes it.
    ///
    /// A row must outlive the redelivery of a delivery whose ACK was lost: the copy is recognised
    /// as a duplicate only while its row is still there, and without it the handlers would run the
    /// message a second time. The mediator keeps an unACKed entry with no time expiry, so no window
    /// covers every case; 31 days covers a device that stays offline for weeks, and is one day past
    /// the 30-day `expires_time` the library puts on a frame, so a frame whose row is gone is
    /// refused as expired before it reaches a handler. A `PENDING` row is never pruned.
    public static let inboxJournalRetention: Duration = .seconds(31 * 24 * 60 * 60)

    /// How long a connection has to stay authenticated before the settled journal rows older than
    /// `inboxJournalRetention` are pruned.
    ///
    /// 5 min is long past the mediator's 2 s dead-owner grace and its 60 s reclaim of unACKed
    /// deliveries, so the previous session's backlog has been redelivered and de-duplicated
    /// against the rows before any of them is deleted.
    public static let inboxJournalPruneSettle: Duration = .seconds(5 * 60)

    /// The shortest time between two prunes of the inbound journal in one process, so a flapping
    /// connection does not run a delete on every re-authentication.
    public static let inboxJournalPruneInterval: Duration = .seconds(24 * 60 * 60)

    /// How many runs of the handlers one journaled frame gets before it is given up on (`DEAD`)
    /// and its delivery ACKed. A run is counted when it starts, so one that fails or never returns
    /// spends its attempt; one cut short by the session closing gives it back. A failed run sends
    /// no ACK, so the mediator redelivers the frame; a `PENDING` row is also replayed at every
    /// session start.
    public static let inboxMaxHandlerAttempts = 5
  }

  /// The wake log and the connection strategy of the maximum anonymity mode
  /// (`docs/protocols/mailboxes.md`).
  public enum Mailbox {
    /// Tags a mailbox may have in the log per day, the bytes of one tag, and of a log page's header.
    public static let tagsPerDay = 48
    public static let tagBytes = 8
    public static let logHeaderBytes = 16
    public static let logMaxEntries = 65_536

    /// The Tor isolation key of the wake stream and the log reads.
    public static let wakeIsolationKey = "nyx-wake"

    /// The fixed text the stream's proof of work uses in place of a DID, and the most bits solved.
    public static let wakePowText = "wake"
    public static let wakePowMaxBits = 28

    /// How long the closed app asks the system to wait before its next read of the log.
    public static let wakeRefreshInterval: Duration = .seconds(30 * 60)

    /// The system lets a refresh task run about 30 s: what is left of it for Tor to be ready, and
    /// the whole read.
    public static let wakeTorReady: Duration = .seconds(18)
    public static let wakePassMax: Duration = .seconds(25)

    /// The log keeps this many days, today's included.
    public static let wakeRetentionDays = 7

    /// The closed app holds tags this many days past today, and its slot list is padded to a
    /// multiple of `wakeSlotPad`.
    public static let wakeAheadDays = 7
    public static let wakeSlotPad = 16

    /// The most mailbox links up at once; the pinned chat's is one of them.
    public static let hotMax = 4

    /// A mailbox link closes after this long with no frame either way.
    public static let mailboxIdleClose: Duration = .seconds(120)

    /// Catch-up: the first dial after a random time up to this, then gaps that average the mean
    /// and stay in range.
    public static let catchUpFirstMax: Duration = .seconds(3)
    public static let catchUpGapMean: Duration = .seconds(8)
    public static let catchUpGapMin: Duration = .seconds(2)
    public static let catchUpGapMax: Duration = .seconds(30)

    /// The gap between one mailbox and the next, so that two are not written on one beat: `raw`
    /// milliseconds drawn from an exponential distribution of mean `catchUpGapMean`, held to
    /// `catchUpGapMin` and `catchUpGapMax`.
    public static func catchUpGap(raw: Double) -> Duration {
      let low = Double(catchUpGapMin.components.seconds) * 1_000
      let high = Double(catchUpGapMax.components.seconds) * 1_000
      return .milliseconds(Int64(min(high, max(low, raw))))
    }

    /// The sweep: the gap between two mailboxes.
    public static let sweepGapMin: Duration = .seconds(30)
    public static let sweepGapMax: Duration = .seconds(90)

    /// The daily main connection at Maximum: the next is due a random time after the last one.
    public static let mainDialGapMin: Duration = .seconds(12 * 60 * 60)
    public static let mainDialGapMax: Duration = .seconds(36 * 60 * 60)

    /// A due one first waits this long, at random, apart from the mailbox links an opened app dials;
    /// at most `mainDialApartLate` when a scan is within `mainDialLate` of its end.
    public static let mainDialApartMin: Duration = .seconds(30)
    public static let mainDialApartMax: Duration = .seconds(180)
    public static let mainDialApartLate: Duration = .seconds(60)
    public static let mainDialLate: Duration = .seconds(48 * 60 * 60)

    /// The wait for it to connect, for another try if it did not, and its length: past `drainSettle`.
    public static let mainDialWait: Duration = .seconds(5 * 60)
    public static let mainDialRetry: Duration = .seconds(60 * 60)
    public static let mainDialHold: Duration = .seconds(180)

    /// How long a new mailbox may take to authenticate, Tor start and proof of work included,
    /// before the contact that wanted it is told it could not be made.
    public static let bringUpTimeout: Duration = .seconds(60)

    /// The move of the older chats: one chat at a time, with gaps that average a share of this
    /// window per chat, kept between the two bounds.
    public static let rotationWindow: Duration = .seconds(7 * 24 * 60 * 60)
    public static let rotationGapMin: Duration = .seconds(30 * 60)
    public static let rotationGapMax: Duration = .seconds(6 * 60 * 60)

    /// After the peer's first frame on a new mailbox the old DID is closed at a random time in this
    /// range; a rebind nobody answered is sent again after the resend delay.
    public static let rotationCloseMin: Duration = .seconds(2 * 24 * 60 * 60)
    public static let rotationCloseMax: Duration = .seconds(5 * 24 * 60 * 60)
    public static let rotationResendAfter: Duration = .seconds(14 * 24 * 60 * 60)

    /// The move back to the main account at a lower level: one chat at a time, about an hour of
    /// open-app time in all, with gaps of 30 seconds to 5 minutes. A rebind the contact has not
    /// answered is given up only after the mediator no longer holds it, 30 days plus a margin.
    public static let moveBackWindow: Duration = .seconds(60 * 60)
    public static let moveBackGapMin: Duration = .seconds(30)
    public static let moveBackGapMax: Duration = .seconds(5 * 60)
    public static let moveBackAbandonAfter: Duration = .seconds(35 * 24 * 60 * 60)
    /// A direct chat that moved onto a mailbox when the level fell has its old DID closed this long
    /// after, at a random time in the range.
    public static let moveBackHastenMin: Duration = .seconds(60)
    public static let moveBackHastenMax: Duration = .seconds(10 * 60)

    /// A group moves when every member answered on its new mailbox, or this long after the rebinds
    /// left: a member who is offline for days must not hold the others on a DID the members who
    /// moved already dropped. Its old DID is then closed at a random time in the second range.
    /// The gap before the rebind of a group is sent again after a frame reached its old DID.
    public static let groupReissueMin: Duration = .seconds(60)
    public static let groupReissueMax: Duration = .seconds(10 * 60)
    /// The gap between the two halves of a leave from a group that is moving.
    public static let groupLeaveGapMin: Duration = .seconds(2 * 60)
    public static let groupLeaveGapMax: Duration = .seconds(15 * 60)
    public static let groupRotationHold: Duration = .seconds(30 * 24 * 60 * 60)
    public static let groupRotationCloseMin: Duration = .seconds(2 * 60 * 60)
    public static let groupRotationCloseMax: Duration = .seconds(12 * 60 * 60)

    /// A mailbox with traffic in the active window is swept once a day, any other once a week.
    public static let sweepActiveWindow: Duration = .seconds(14 * 24 * 60 * 60)
    public static let sweepActivePeriod: Duration = .seconds(24 * 60 * 60)
    public static let sweepIdlePeriod: Duration = .seconds(7 * 24 * 60 * 60)
  }

  /// Invitations and pairing.
  public enum Invite {
    /// How long a QR code or link works, as the app says it, counted from when it was generated. An
    /// INVITE is judged by `inviteKeyTTL`.
    public static let pendingConnectionTTL: Duration = .seconds(24 * 60 * 60)

    /// How long the mediator keeps the ML-KEM key of a QR code or link (`PREKEY_TTL` in
    /// navia-server). An INVITE that reached the mediator later than this is rejected without a
    /// modal. It is two hours longer than the 24 hours the app shows: until the key is gone the
    /// other person's app still opens the code, and refusing it then would leave them waiting for an
    /// accept that cannot come.
    public static let inviteKeyTTL: Duration = .seconds(26 * 60 * 60)

    /// How long this device keeps trying to finish an accept whose INVITE-ACCEPT the mediator
    /// never confirmed, counted from when the accept was recorded.
    ///
    /// Separate from `pendingConnectionTTL` on purpose: that TTL counts from when the QR code was
    /// generated and stops strangers replaying a nonce. A recorded accept has already bound the
    /// nonce to one sender, who may already show the chat as live, so it gets time counted from
    /// the accept.
    public static let unconfirmedAcceptTTL: Duration = .seconds(30 * 24 * 60 * 60)

    /// How long to wait before sending an accept again when the mediator did not confirm it and
    /// the socket stayed up. An accept whose socket dropped is sent again on the next
    /// authenticated connect instead.
    public static let unconfirmedAcceptRetryDelay: Duration = .seconds(30)

    /// The length of a nonce: 128 bits rendered as lower-case hex.
    public static let nonceHexLength = 32

    /// The longest display name a QR payload carries, in UTF-16 code units, as Android's
    /// `String.length` counts.
    public static let maxQRNameLength = 64

    /// The prefix of every DID exchanged through the QR flow, a peer DID.
    public static let didPeerPrefix = "did:peer:"

    /// How long a one-time word code, and its slot at the mediator, lives.
    public static let codeTTL: Duration = .seconds(24 * 60 * 60)

    /// How long after a code, QR code or link expires its owner can still answer a request for it.
    public static let codeRequestWindow: Duration = .seconds(7 * 24 * 60 * 60)

    /// How long an invite can still be accepted, counted from when it was generated. The side that
    /// opened it waits as long, counted from when it did, so it never gives up before the owner
    /// must.
    public static let pendingRequestTTL: Duration = pendingConnectionTTL + codeRequestWindow

    /// How long a main connection has to hold, and to bring nothing, before all that waited at the
    /// mediator when it came up is taken as received, so that an invite with no request can go:
    /// twice the 60 s after which the mediator sends an unACKed delivery again.
    public static let drainSettle: Duration = .seconds(120)

    /// How often that connection is looked at meanwhile. A look that comes a whole step late found
    /// the app suspended, and the quiet before it counts for nothing.
    public static let drainStep: Duration = .seconds(10)

    /// How many one-time codes an account may have live at the mediator; the oldest code nobody
    /// has requested is revoked to make room for a new one.
    public static let maxLiveCodes = 16

    /// The most characters a typed or pasted code is read from, and the most scalars of the
    /// note a request carries.
    public static let maxCodeInput = 256
    public static let maxCodeNote = 140
  }

  /// Group chats.
  public enum Group {
    /// The most entries of one `group-members` roster frame that the app applies. Entries past
    /// this bound are dropped, and a fixed-text warning is logged.
    ///
    /// The bound is per frame, not per group. The roster is built by a co-member, and every entry
    /// naming a DID the group does not list yet costs a lookup and an insert inside the
    /// transaction that holds the database write lock, while the single inbound pipeline waits
    /// for it. The bound keeps one frame with thousands of entries from stalling both.
    public static let maxRosterEntries = 256

    /// The most `group-remove` frames one group keeps from one sender who is a current member of
    /// it, while we do not know who created the group (`docs/protocols/groups.md`, "Leaving and
    /// removal"). A new one past the bound pushes out that sender's oldest, and nobody else's.
    ///
    /// Any authenticated sender who knows the group id can have a removal kept, because only the
    /// creator, once known, tells a valid one from the rest. The bound keeps such frames from
    /// growing the table without end, and keeping it per sender keeps one sender's frames from
    /// pushing out the creator's.
    public static let maxPendingRemovalsPerMember = 64

    /// The most `group-remove` frames one group keeps, all together, from senders that are not a
    /// current member of it, while we do not know who created the group
    /// (`docs/protocols/groups.md`, "Leaving and removal"). A new one past the bound pushes out the
    /// oldest of those, never a current member's.
    ///
    /// Such a sender is a DID the group has no row for yet (anybody can mint one), or a member who
    /// left since. The bound is shared because a flood of fresh DIDs would fill any bound per
    /// sender, one row each.
    public static let maxPendingRemovalsFromNonMembers = 16

    /// How long a removal waits for its sender to turn out to be the group's admin
    /// (`docs/protocols/groups.md`, "Handing the group over").
    public static let pendingRemovalMaxAge: Duration = .seconds(30 * 24 * 60 * 60)

    /// How long the session of an admin who left from a linked device is kept for their own phone to
    /// be heard.
    public static let keptSessionMaxAge: Duration = .seconds(30 * 24 * 60 * 60)

    /// How long a linked device of the admin waits before its own leave of a group its main device
    /// left, so that the main device's, which alone names the next admin, is taken first.
    public static let linkedAdminLeaveHold: Duration = .seconds(10 * 60)

    /// How close to our clock the mediator's time of a `group-remove` has to be for the removal to
    /// count as taken as it arrived, so that every member is told we are gone.
    public static let liveRemovalWindow: Duration = .seconds(10)

    /// The longest the `group-leave` that answers such a removal waits, at a random moment: one that
    /// left at once would show the mediator that both came from one group.
    public static let removedAnswerMaxDelay: Duration = .seconds(30)

    /// How long a member has to have been silent before what it may have missed is sent again
    /// (`docs/protocols/groups.md`, "A member who was away"): the 30 days the mediator keeps a
    /// frame, less one.
    public static let catchUpAbsence: Duration = .seconds(29 * 24 * 60 * 60)

    /// How long before we took a frame its sender may have been away already: the 30 days the
    /// mediator keeps a frame, and one more.
    public static let catchUpLookBack: Duration = .seconds(31 * 24 * 60 * 60)

    /// A change noted more recently than this still waits for every member at the mediator, even
    /// when we heard of it a week late.
    public static let catchUpKept: Duration = .seconds(23 * 24 * 60 * 60)

    /// How many members of a group answer one who is back, on average, besides the creator.
    public static let catchUpHelpers = 10

    /// Each answer leaves at a random moment between these two, so they do not arrive together.
    public static let catchUpMinDelay: Duration = .seconds(30)
    public static let catchUpMaxDelay: Duration = .seconds(180)

    /// The most chat and attachment frames one group keeps for senders its roster does not name
    /// yet. A new one past the bound pushes out the oldest.
    public static let maxPendingFramesPerGroup = 200

    /// The most of those one sender may hold, so a stranger's flood cannot push out a member's
    /// first messages.
    public static let maxPendingFramesPerSender = 50

    /// The most bytes of those frames one sender may hold, so a few large frames cannot fill the
    /// group's budget.
    public static let maxPendingBytesPerSender = 1_024 * 1_024

    /// The most bytes of those frames one group keeps in all. A new frame past the bound pushes
    /// out the oldest.
    public static let maxPendingBytesPerGroup = 4 * 1_024 * 1_024

    /// How long such a frame waits for the roster before it is dropped: 7 days.
    public static let pendingFrameMaxAgeMs: Int64 = 7 * 24 * 60 * 60 * 1000

    /// The most members a group has, ourselves included. A group has no group key
    /// (navia's `docs/protocol.md`): a message is one Olm encryption and one pack per
    /// member, and a group of N costs N(N-1)/2 handshakes, so the size is bounded. An invite that
    /// would go past it is refused, an accept past it is not linked, and a roster entry past it is
    /// not added.
    public static let maxMembers = 100
  }

  /// The pairwise Olm ratchet (navia's `docs/protocol.md`).
  public enum Ratchet {
    /// The most sessions kept per (our DID, peer DID) pair; the oldest beyond it go.
    public static let maxSessionsPerPair = 4

    /// The least time between two `init {failed}` the app sends one peer.
    public static let initFailedMinInterval: Duration = .seconds(10 * 60)

    /// An `init` whose outer `created_time` is older than this is refused.
    public static let initMaxAge: Duration = .seconds(30 * 24 * 60 * 60)

    /// The most `init` frames from unknown group DIDs held while no roster lists them.
    public static let maxHeldInits = 64

    /// How long a held `init` waits for a roster to list its sender.
    public static let heldInitTTL: Duration = .seconds(10 * 60)

    /// The most undelivered outgoing messages re-enqueued to one peer after a reset.
    public static let maxResendPerPeer = 500

    /// The least time between two resends of history to one peer. An `init` that asks for a
    /// resend is taken whenever it is newer than the last, so what it costs the device (up to
    /// `maxResendPerPeer` messages, twice over in a group) is bounded here instead: a resend that
    /// comes sooner stays owed and is sent when the time is up.
    public static let resendMinInterval: Duration = .seconds(10 * 60)

    /// How old an outgoing message may be and still be re-enqueued after a reset.
    public static let resendMaxAge: Duration = .seconds(30 * 24 * 60 * 60)
  }

  /// Attachments (`docs/protocols/attachments.md`, "Lifetimes").
  public enum Attachments {
    /// R: how long the mediator keeps an uploaded blob, counted from its upload. It answers
    /// `gone` for any object this old or older.
    public static let blobRetention: Duration = .seconds(30 * 24 * 60 * 60)

    /// R − 1 day: an outbox replay or a resend reuses an uploaded blob only while `uploaded_at`
    /// plus this is still ahead by the local clock, so the descriptor reaches its recipients
    /// while the blob is still there to fetch. Past it, the message stays failed and a resend
    /// sends it as a new message, with a new upload under a new key.
    public static let replayWindow: Duration = blobRetention - .seconds(24 * 60 * 60)
  }

  /// Input validation. Lengths are in UTF-16 code units, as Android's `String.length` counts.
  public enum Validation {
    public static let minDisplayNameLength = 2
    public static let maxDisplayNameLength = 25
    public static let maxNicknameLength = 50
    /// The longest message text or caption.
    public static let maxMessageLength = 1_000
  }

  /// The retry policy.
  public enum Retry {
    public static let initialDelay: Duration = .seconds(1)
    public static let maxDelay: Duration = .seconds(10)
  }

  /// Logging.
  public enum Logging {
    /// A request slower than this gets a timing line: Android's `PERFORMANCE_THRESHOLD_MS`, which
    /// its OkHttp `LoggingInterceptor` reads.
    public static let performanceThreshold: Duration = .milliseconds(1_000)
  }

  /// The user interface.
  public enum UI {
    /// The tick of a countdown on screen, such as a PIN lockout's.
    public static let countdownInterval: Duration = .seconds(1)

    /// How long after a passing refusal of the biometric prompt, with the app active, the login
    /// asks once more.
    public static let biometricSecondTryDelay: Duration = .milliseconds(1_500)
  }
}
