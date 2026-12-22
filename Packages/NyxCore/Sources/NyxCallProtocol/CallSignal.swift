import Foundation

/// What a call carries: audio always, video when asked for (`docs/protocols/calls.md`, "The call
/// protocol `navia-call/1.0`", `media`).
public enum CallMedia: String, Sendable, Hashable, CaseIterable {
  case audio
  case video
}

/// Why a call ended (`docs/protocols/calls.md`, "The call protocol `navia-call/1.0`", `end`). An
/// unknown reason on the wire reads as `failed`.
public enum EndReason: String, Sendable, Hashable, CaseIterable {
  /// After the call connected, either side.
  case hangup
  /// The caller gave up before an answer.
  case cancelled
  /// The caller's ring timeout.
  case timeout
  /// The callee declined, with Navia open.
  case declined
  /// The callee declined from "Busy" while in another call.
  case busy
  /// Media could not be established, re-established or kept relay-only.
  case failed
  /// The loser of simultaneous offers.
  case glare
  /// Another device of the callee answered: the caller tells the devices that still ring, which
  /// log no missed call.
  case elsewhere
}

/// Why a `renegotiate` was sent (`docs/protocols/calls.md`, "The call protocol `navia-call/1.0`").
public enum RenegotiateReason: String, Sendable, Hashable, CaseIterable {
  case iceRestart = "ice_restart"
  case media
}

/// One ICE candidate of an `ice` batch (`docs/protocols/calls.md`, "The call protocol
/// `navia-call/1.0`").
public struct CallCandidate: Sendable, Hashable {
  public var candidate: String
  public var sdpMid: String?
  public var sdpMLineIndex: Int32

  public init(candidate: String, sdpMid: String?, sdpMLineIndex: Int32) {
    self.candidate = candidate
    self.sdpMid = sdpMid
    self.sdpMLineIndex = sdpMLineIndex
  }
}

/// One `navia-call/1.0` message (`docs/protocols/calls.md`, "The call protocol `navia-call/1.0`"):
/// its `call_id`, its `seq` and what it says.
public struct CallSignal: Sendable, Hashable {
  /// What a signal says.
  public enum Payload: Sendable, Hashable {
    /// Caller to callee. `rev` is 1.
    case offer(rev: Int64, media: Set<CallMedia>, sdp: String)
    /// Callee to caller; also answers a `renegotiate`, with that one's `rev`.
    case answer(rev: Int64, media: Set<CallMedia>, sdp: String)
    /// Either direction, batched. `complete` marks the end of candidates for `ufrag`.
    case ice(ufrag: String, candidates: [CallCandidate], complete: Bool)
    /// Either direction, during a call.
    case renegotiate(rev: Int64, reason: RenegotiateReason, media: Set<CallMedia>, sdp: String)
    /// Either direction.
    case end(EndReason)
    /// Either direction: the sender started or stopped sharing its screen over its video. It carries
    /// no description, so the receiver only changes how it draws the picture.
    case screenShare(sharing: Bool)
    /// Reserved: v1 never sends it and accepts it.
    case ringing
  }

  public var callId: String
  public var seq: Int64
  public var payload: Payload

  public init(callId: String, seq: Int64, payload: Payload) {
    self.callId = callId
    self.seq = seq
    self.payload = payload
  }

  /// The last path segment of the DIDComm type: `offer`, `answer`, `ice`, `renegotiate`, `end`,
  /// `screen_share` or `ringing`.
  public var kind: Kind {
    switch payload {
    case .offer: .offer
    case .answer: .answer
    case .ice: .ice
    case .renegotiate: .renegotiate
    case .end: .end
    case .screenShare: .screenShare
    case .ringing: .ringing
    }
  }

  /// The seven types.
  public enum Kind: String, Sendable, Hashable, CaseIterable {
    case offer, answer, ice, renegotiate, end, ringing
    case screenShare = "screen_share"

    /// The DIDComm `type`.
    public var type: String { CallConstants.typePrefix + rawValue }

    /// The relay `ttl_s` of this type (`docs/protocols/calls.md`, "State machine"): 24 h for an
    /// offer and an end, else 60 s.
    public var relayTtlSeconds: Int64 {
      switch self {
      case .offer, .end: CallConstants.longTtlSeconds
      case .answer, .ice, .renegotiate, .screenShare, .ringing: CallConstants.shortTtlSeconds
      }
    }
  }
}

/// A call id: a lowercase UUID v4 minted by the caller (`docs/protocols/calls.md`, "The call
/// protocol `navia-call/1.0`").
public enum CallId {
  /// A new call id.
  public static func make() -> String {
    UUID().uuidString.lowercased()
  }

  /// True for a lowercase UUID v4, the only shape a call id may have.
  public static func isValid(_ text: String) -> Bool {
    let bytes = Array(text.utf8)
    guard bytes.count == 36 else { return false }
    for (index, byte) in bytes.enumerated() {
      switch index {
      case 8, 13, 18, 23:
        if byte != UInt8(ascii: "-") { return false }
      case 14:
        if byte != UInt8(ascii: "4") { return false }
      case 19:
        if !(byte == UInt8(ascii: "8") || byte == UInt8(ascii: "9") || byte == UInt8(ascii: "a")
          || byte == UInt8(ascii: "b"))
        {
          return false
        }
      default:
        let isDigit = byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
        let isLowerHex = byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "f")
        if !(isDigit || isLowerHex) { return false }
      }
    }
    return true
  }

  /// True when `ours` loses a glare against `theirs`: the lower id wins (`docs/protocols/calls.md`,
  /// "State machine"), compared byte for byte.
  public static func loses(_ ours: String, against theirs: String) -> Bool {
    theirs.utf8.lexicographicallyPrecedes(ours.utf8)
  }
}
