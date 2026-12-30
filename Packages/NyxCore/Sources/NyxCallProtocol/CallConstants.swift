import NyxFoundation

/// The constants of the call protocol (`docs/protocols/calls.md`, "State machine"), the one table
/// both apps and the mediator read. Durations are in milliseconds, so the state machine's monotonic
/// clock reads them as they are.
public enum CallConstants {
  /// How long the caller rings before it gives up: 60 s.
  public static let ringTimeoutMs: Int64 = 60_000

  /// An offer rings only while its queue age is below this: 50 s. One the person answered before it
  /// was read is taken until `ringTimeoutMs`, as its caller still rings.
  public static let answerableAgeMs: Int64 = 50_000

  /// An offer this old or older was drained from the queue, and its `end` may be the next message
  /// waiting: it is held for `offerHoldMs` before it rings, with its deadline unchanged.
  public static let offerHoldMinAgeMs: Int64 = 2_000
  public static let offerHoldMs: Int64 = 1_500

  /// The wait for the AUTH of a push-woken answer, and then for its first offer: 15 s each.
  public static let fetchingWaitMs: Int64 = 15_000
  /// The first of the two over Tor, which has to start and find the onion service: 30 s.
  public static let fetchingWaitTorMs: Int64 = 30_000

  /// The wait for the grant of an `ice-servers-request`. A mailbox's link is closed while idle and
  /// is brought up first, then the mediator replies; 5 s of slack keep this timer behind both. A
  /// main socket's request ends on its own reply timeout well before this.
  public static let grantWaitMs: Int64 =
    AppConstants.Mailbox.bringUpTimeout.wholeMilliseconds
    + AppConstants.Mediator.controlReplyTimeout.wholeMilliseconds + 5_000

  /// How long ICE may take to connect: 20 s.
  public static let connectTimeoutMs: Int64 = 20_000

  /// `disconnected` for this long starts an ICE restart: 3 s.
  public static let disconnectedRestartMs: Int64 = 3_000

  /// A call that cannot reconnect in this time ends `failed`: 30 s.
  public static let giveUpReconnectingMs: Int64 = 30_000

  /// ...or after this many restarts inside `restartWindowMs`.
  public static let maxRestarts = 3
  public static let restartWindowMs: Int64 = 60_000

  /// A half-trickle offer or answer waits this long for gathering: 1.5 s.
  public static let halfTrickleWaitMs: Int64 = 1_500

  /// An `ice` batch is flushed this long after its first candidate, or at `iceBatchMax`.
  public static let iceBatchMs: Int64 = 250
  public static let iceBatchMax = 16

  /// A remote `prflx` that matches no signalled relay address is re-checked after this long.
  public static let remoteStatsRecheckMs: Int64 = 2_000

  /// An ICE restart whose answer is not here this long after a socket came back is made again: 2 s.
  public static let restartAnswerWaitMs: Int64 = 2_000

  /// A TURN credential's lifetime: 600 s.
  public static let turnTtlSeconds: Int64 = 600
  /// The wait before a failed refresh of the TURN credentials is asked for again: 15 s.
  public static let turnRefreshRetryMs: Int64 = 15_000

  /// The local ring deadline of a push-woken ring without a network time: 40 s after receipt.
  public static let ringDeadlineWithoutNetworkTimeMs: Int64 = 40_000

  /// The local ring deadline of a push-woken
  /// ring with one: `max(10 s, 50 s - clamp(age, 0, 40 s))`.
  public static let ringDeadlineBaseMs: Int64 = 50_000
  public static let ringDeadlineMinMs: Int64 = 10_000
  public static let ringDeadlineMaxPushAgeMs: Int64 = 40_000

  /// More than this many rings from one peer inside `ringSpamWindowMs` become silent missed calls.
  public static let ringSpamLimit = 3
  public static let ringSpamWindowMs: Int64 = 120_000

  /// The foreground redial after a ring wake with a usable session and no offer: 5 s.
  public static let foregroundRedialMs: Int64 = 5_000

  /// How long after its offer a call's push can still arrive: the mediator sends it at once, or 6 s
  /// later when the offer is not ACKed, and APNs never keeps one for later.
  public static let latePushMs: Int64 = 8_000

  /// How much later than it did a call can seem to have been queued: its offer's own way here,
  /// which takes seconds over Tor.
  public static let queuedAtErrorMs: Int64 = 5_000

  /// The last this many `seq` values of a call are remembered for deduplication.
  public static let seqWindow = 256

  /// `call_seen` keeps a call's hash for 30 days, the visible log for 90.
  public static let callSeenRetentionDays = 30
  public static let logRetentionDays = 90

  /// The relay `ttl_s` of an `offer` and an `end`: 24 h.
  public static let longTtlSeconds: Int64 = 86_400

  /// The relay `ttl_s` of every other signal: 60 s.
  public static let shortTtlSeconds: Int64 = 60

  /// Limits of one signal (`docs/protocols/calls.md`, "The call protocol `navia-call/1.0`").
  public static let maxSdpCharacters = 32_768
  public static let maxCandidatesPerBatch = 16
  public static let maxCandidateCharacters = 512
  public static let maxSdpMidCharacters = 32
  public static let maxMLineIndex: Int64 = 63
  public static let maxMediaEntries = 8
  public static let maxInnerMessageBytes = 48 * 1_024

  /// The most a sender's body may take: the inner message limit, less two DIDs of 2 048 bytes and
  /// 512 bytes for the message's id, type and punctuation. nyx-android's budget to the byte.
  public static let senderMaxBodyBytes = maxInnerMessageBytes - 2 * 2_048 - 512
  public static let maxRelayBodyBytes = 64 * 1_024

  /// The namespace of the call protocol.
  public static let typePrefix = "https://didcomm.org/navia-call/1.0/"
}
