import Foundation
import NyxDomain
import NyxFoundation
import NyxOnion
import NyxProtocol
import os

/// The values the socket manager keeps its state and its pipeline stages in.
extension WebSocketManager {
  /// A dial, probe, redial or prune running in a task of its own. It counts as active from its
  /// launch until it is cancelled or returns: Kotlin's `Job.isActive`.
  struct Job: Sendable {
    let id: UInt64
    let task: Task<Void, Never>
  }

  /// The AUTH of the connection of `generation`.
  struct ConnectionAuth: Sendable {
    let generation: Int
    let authMessageID: String
    /// True once the mediator's own ACK naming `authMessageID` was decoded; a later copy changes
    /// nothing.
    var ackSeen = false
    /// The session that ACK carried, or nil when it carried none.
    var session: MediatorSession?
  }

  /// The connection state, guarded by `stateLock`.
  struct State: Sendable {
    var socket: (any WebSocketTransport)?
    var reconnectJob: Job?
    var backoff = ReconnectBackoff()
    /// True while the dial in `reconnectJob` is waiting out a backoff, false while it packs or is
    /// about to. Meaningless while no dial is running.
    var dialWaitingInBackoff = false
    /// True while no connection is wanted: from construction until `connect()`, and again from
    /// `disconnect()` on.
    var intentionalDisconnect = true
    /// True from `expectClose(_:)` until `expectClose(false)` takes it back or `disconnect()` ends
    /// the connection (the wipe): `connect()` refuses meanwhile. The mediator is about to end this
    /// connection for good (the account delete), so no dial is wanted, but the frame that asks for
    /// it still goes out (`sendOnConnection`).
    var closeExpected = false
    var livenessJob: Job?
    var networkRedialJob: Job?
    var pruneJob: Job?
    /// The current default network as last reported, or nil while there is none or it is
    /// unknown.
    var defaultNetworkHandle: Int64?
    /// The default network when the current socket was dialled, or nil when that was unknown.
    var socketNetworkHandle: Int64?
    /// True from the loss of the default network until a new one is reported.
    var defaultNetworkLost = false
    /// True while the system blocks this app's traffic on the default network.
    var defaultNetworkBlocked = false
    /// The received-frame count of the latest dial's socket.
    var socketFramesReceived = FrameCounter()
    /// Identifies the current dial attempt; each socket's events carry the one it was opened for.
    var connectionGeneration = 0
    /// Every generation below this belongs to a connection `disconnect()` ended.
    var retiredBelow = 0
    var connectionAuth: ConnectionAuth?
    /// Whether the onion AUTH has been redialled once at once for a `pow_required` answer since the
    /// last authenticated connection: the first answer redials without delay and at the dearer
    /// proof, a second goes through the backoff.
    var powRedialed = false
    /// The device clock's lead over the mediator's, one estimate per connection, by generation.
    /// A redial adds the next one without touching the last: frames of the previous socket may
    /// still be queued for decoding, and they are read with the estimate of their own socket.
    var clockOffsets: [Int: MediatorClockOffset] = [:]
    /// When the inbound journal was last pruned, by the wall clock, or 0.
    var lastPruneAtMillis: Int64 = 0
    /// When `updateRequired` was last raised, or its probe last claimed, by the wall clock.
    var updateRequiredProbedAtMillis: Int64 = 0
    var releaseProbeJob: Job?
    /// Both clocks as they read when the latest connection's AUTH ACK was accepted.
    var authAnchor: AuthAnchor?
    var activeJobs: Set<UInt64> = []
    var lastJobID: UInt64 = 0

    func isActive(_ job: Job?) -> Bool {
      guard let job else { return false }
      return activeJobs.contains(job.id)
    }
  }

  /// The wall and the monotonic clock as they read when the AUTH ACK of connection `generation`
  /// unpacked, which proves the wall clock was right then. The wall clock running away from the
  /// monotonic one afterwards is a clock set by hand (`WebSocketManager.clockMovedSinceAuth`).
  struct AuthAnchor: Sendable {
    let generation: Int
    let wallMillis: Int64
    let monotonic: ContinuousClock.Instant
  }

  /// One raw frame as the socket of `generation` received it.
  struct InboundFrame: Sendable {
    let text: String
    let generation: Int
    /// The frame's share of the inbound budget, held until the stage that is done with it, or the
    /// message decoded from it, releases it; nil for a frame fed without a socket's budget.
    let charge: InboundCharge?
    /// The whistle link that offered the frame, or nil for a frame of the main socket. A frame with
    /// an origin lives and dies with that origin, never with the main socket's connection.
    var origin: (any InboundOrigin)? = nil
    /// The queue age of a call-lane delivery (`MediatorEnvelope.callLane(_:missingAgeMs:)`), nil
    /// elsewhere.
    var callAgeMs: Int64? = nil
    /// The ring id of a call-lane delivery of the main socket; a link's wake log is its ring.
    var callRingID: String? = nil
    /// True for the mark `endConnection(_:)` queues behind the last control frame of the
    /// connection of `generation`; it has no text.
    var endsConnection = false
  }

  /// One message ready for the handlers.
  struct DecodedMessage: Sendable {
    /// The document every handler receives; empty for a frame that failed to unpack, which has no
    /// handler.
    let handlerJSON: String
    /// The DIDComm message id; nil for a frame that failed to unpack.
    let messageID: String?
    /// The proven sender of the message, the `from` of the unpacked message; nil for a frame that
    /// failed to unpack.
    let senderDID: String?
    /// The journal key of the frame (`FrameDigest`); nil for a frame that failed to unpack.
    let frameDigest: String?
    /// What to ACK once the handlers have returned, or nil to ACK nothing.
    let ackTarget: String?
    let generation: Int
    /// True for an ACK- or NACK-typed frame, for every direct frame of the mediator's and for a
    /// frame that failed to unpack: ACKed by `ackTarget` when it has one, and never journaled or
    /// handed to a handler.
    let transportOnly: Bool
    /// The share of the inbound budget of the frame this was decoded from, released once the
    /// dispatch stage is done with it.
    let charge: InboundCharge?
    /// The DIDComm type of the unpacked message; nil for a frame that failed to unpack.
    var type: String? = nil
    /// The frame of type `navia-ratchet/1.0/msg`, still sealed: `handlerJSON` is empty and
    /// `messageID` is the random outer id until `admit(_:candidate:)` has decrypted it in the
    /// journal transaction; nil for every other message.
    var ratchetFrame: RatchetFrame? = nil
    /// The mediator's receive time of the delivery, on this device's clock; the handler document
    /// of a ratchet frame is built from it after the decrypt.
    var receivedAt: Int64? = nil
    /// The whistle link the frame came from, which settles its ACK; nil for the main socket.
    var origin: (any InboundOrigin)? = nil
  }

  /// One delivery ACK waiting for the ACK sender.
  struct PendingAck: Sendable {
    let target: String
    let generation: Int
  }

  struct Handler: Sendable {
    let id: String
    let body: MessageHandler
  }
}
