import NyxProtocol

/// The body of a `navia-call/1.0` message as JSON, and back (`docs/protocols/calls.md`, "The call
/// protocol `navia-call/1.0`"). The envelope (`id`, `type`, `from`, `to`) belongs to the pack; this
/// is the `type` and the `body`.
///
/// A body carries `call_id` and `seq` and never a timestamp, an expiry, a device or app
/// identifier or a display name. Unknown members are ignored on the way in.
public enum CallSignalCodec {
  private static let fieldCallId = "call_id"
  private static let fieldSeq = "seq"
  private static let fieldRev = "rev"
  private static let fieldMedia = "media"
  private static let fieldSdp = "sdp"
  private static let fieldUfrag = "ufrag"
  private static let fieldCandidates = "candidates"
  private static let fieldComplete = "complete"
  private static let fieldCandidate = "candidate"
  private static let fieldSdpMid = "sdp_mid"
  private static let fieldSdpMLineIndex = "sdp_m_line_index"
  private static let fieldReason = "reason"
  private static let fieldSharing = "sharing"

  /// Why a signal could not be encoded.
  public enum EncodeError: Error, Sendable, Equatable {
    /// The signal breaks a limit of `docs/protocols/calls.md`: `sdp`, the candidates, or the inner
    /// message's size.
    case overLimit
    /// The body is one the receiver's reading of the protocol would drop.
    case invalid
  }

  /// The `type` and the serialised `body` of `signal`.
  ///
  /// - Throws: `EncodeError.overLimit` for an `sdp` over 32 768 characters, more than 16
  ///   candidates in a batch, a candidate over 512 characters, or a body over
  ///   `CallConstants.senderMaxBodyBytes`; `EncodeError.invalid` for a body `decode` would refuse.
  public static func encode(_ signal: CallSignal) throws(EncodeError) -> (
    type: String, body: String
  ) {
    var body = JSONObject()
    body.put(fieldCallId, signal.callId)
    body.put(fieldSeq, signal.seq)
    switch signal.payload {
    case .offer(let rev, let media, let sdp), .answer(let rev, let media, let sdp):
      try checkSdp(sdp)
      body.put(fieldRev, rev)
      body.put(fieldMedia, mediaArray(media))
      body.put(fieldSdp, sdp)
    case .renegotiate(let rev, let reason, let media, let sdp):
      try checkSdp(sdp)
      body.put(fieldRev, rev)
      body.put(fieldReason, reason.rawValue)
      body.put(fieldMedia, mediaArray(media))
      body.put(fieldSdp, sdp)
    case .ice(let ufrag, let candidates, let complete):
      guard candidates.count <= CallConstants.maxCandidatesPerBatch else { throw .overLimit }
      var array = JSONArray()
      for candidate in candidates {
        guard candidate.candidate.count <= CallConstants.maxCandidateCharacters else {
          throw .overLimit
        }
        var entry = JSONObject()
        entry.put(fieldCandidate, candidate.candidate)
        if let mid = candidate.sdpMid, !mid.isEmpty { entry.put(fieldSdpMid, mid) }
        entry.put(fieldSdpMLineIndex, Int64(candidate.sdpMLineIndex))
        array.put(.object(entry))
      }
      body.put(fieldUfrag, ufrag)
      body.put(fieldCandidates, array)
      body.put(fieldComplete, complete)
    case .end(let reason):
      body.put(fieldReason, reason.rawValue)
    case .screenShare(let sharing):
      body.put(fieldSharing, sharing)
    case .ringing:
      break
    }
    guard let text = body.serialized(), text.utf8.count <= CallConstants.senderMaxBodyBytes else {
      throw .overLimit
    }
    // What a receiver would drop is not sent
    guard decode(type: signal.kind.type, body: text) != nil else { throw .invalid }
    return (signal.kind.type, text)
  }

  /// The signal `body` carries for `type`, or nil when `type` is not one of the seven, the body is
  /// not an object, `call_id` is not a lowercase UUID v4, `seq` is not an integer of at least 1,
  /// or a member the type needs is missing, of another type or over its limit
  /// (`docs/protocols/calls.md`, "The call protocol `navia-call/1.0`"). The rules are
  /// nyx-android's `CallSignalCodec.parse`, member for member.
  public static func decode(type: String, body: String) -> CallSignal? {
    guard type.hasPrefix(CallConstants.typePrefix),
      let kind = CallSignal.Kind(rawValue: String(type.dropFirst(CallConstants.typePrefix.count))),
      let object = try? JSONObject(parsing: body)
    else { return nil }
    guard case .string(let callId) = object.opt(fieldCallId), CallId.isValid(callId),
      case .integer(let seq) = object.opt(fieldSeq), seq >= 1
    else { return nil }
    func make(_ payload: CallSignal.Payload) -> CallSignal {
      CallSignal(callId: callId, seq: seq, payload: payload)
    }
    switch kind {
    case .offer:
      // The first revision of the protocol is the only one there is
      guard revision(object) == 1, let sdp = sdpOf(object), let media = mediaOf(object) else {
        return nil
      }
      return make(.offer(rev: 1, media: media, sdp: sdp))
    case .answer:
      guard let rev = revision(object), let sdp = sdpOf(object), let media = mediaOf(object) else {
        return nil
      }
      return make(.answer(rev: rev, media: media, sdp: sdp))
    case .renegotiate:
      guard let rev = revision(object), case .string(let reason) = present(object, fieldReason),
        let media = mediaOf(object), let sdp = sdpOf(object)
      else { return nil }
      // A reason this build does not know is a restart of ICE, as on Android
      return make(
        .renegotiate(
          rev: rev, reason: RenegotiateReason(rawValue: reason) ?? .iceRestart, media: media,
          sdp: sdp))
    case .ice:
      return iceSignal(object).map { make($0) }
    case .end:
      // An `end` that names no reason is a plain hang-up; one that names a reason this build does
      // not know is a failure, and one that is not text is refused
      switch present(object, fieldReason) {
      case nil: return make(.end(.hangup))
      case .string(let text): return make(.end(EndReason(rawValue: text) ?? .failed))
      default: return nil
      }
    case .screenShare:
      guard case .bool(let sharing) = present(object, fieldSharing) else { return nil }
      return make(.screenShare(sharing: sharing))
    case .ringing:
      return make(.ringing)
    }
  }

  private static func iceSignal(_ object: JSONObject) -> CallSignal.Payload? {
    guard case .string(let ufrag) = present(object, fieldUfrag), isUfrag(ufrag),
      let entries = object.optJSONArray(fieldCandidates),
      entries.count <= CallConstants.maxCandidatesPerBatch
    else { return nil }
    var candidates: [CallCandidate] = []
    for index in 0..<entries.count {
      guard let entry = entries.optJSONObject(index), let candidate = candidateOf(entry) else {
        return nil
      }
      candidates.append(candidate)
    }
    let complete: Bool
    switch present(object, fieldComplete) {
    case nil: complete = false
    case .bool(let value): complete = value
    default: return nil
    }
    if candidates.isEmpty && !complete { return nil }
    return .ice(ufrag: ufrag, candidates: candidates, complete: complete)
  }

  private static func candidateOf(_ entry: JSONObject) -> CallCandidate? {
    guard case .string(let text) = present(entry, fieldCandidate),
      (1...CallConstants.maxCandidateCharacters).contains(text.count),
      case .integer(let line) = present(entry, fieldSdpMLineIndex),
      (0...CallConstants.maxMLineIndex).contains(line)
    else { return nil }
    var mid: String?
    switch present(entry, fieldSdpMid) {
    case nil: break
    case .string(let value) where (1...CallConstants.maxSdpMidCharacters).contains(value.count):
      mid = value
    default: return nil
    }
    return CallCandidate(candidate: text, sdpMid: mid, sdpMLineIndex: Int32(line))
  }

  /// RFC 8839 `ice-ufrag`: 4 to 256 of `A-Z a-z 0-9 + /`.
  private static func isUfrag(_ text: String) -> Bool {
    (4...256).contains(text.utf8.count)
      && text.utf8.allSatisfy { byte in
        switch byte {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
          UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "+"), UInt8(ascii: "/"):
          true
        default: false
        }
      }
  }

  /// The member `name`, with JSON `null` read as absent.
  private static func present(_ object: JSONObject, _ name: String) -> JSONValue? {
    guard let value = object.opt(name), value != .null else { return nil }
    return value
  }

  private static func checkSdp(_ sdp: String) throws(EncodeError) {
    guard sdp.count <= CallConstants.maxSdpCharacters else { throw .overLimit }
  }

  private static func revision(_ object: JSONObject) -> Int64? {
    guard case .integer(let rev) = present(object, fieldRev), rev >= 1 else { return nil }
    return rev
  }

  private static func sdpOf(_ object: JSONObject) -> String? {
    guard case .string(let sdp) = present(object, fieldSdp), !sdp.isEmpty,
      sdp.count <= CallConstants.maxSdpCharacters
    else { return nil }
    return sdp
  }

  /// No `media` is an audio call. Otherwise one to eight text entries, `audio` among them; an
  /// unknown entry is ignored. Nil when the member breaks that.
  private static func mediaOf(_ object: JSONObject) -> Set<CallMedia>? {
    guard let value = present(object, fieldMedia) else { return [.audio] }
    guard case .array(let entries) = value,
      (1...CallConstants.maxMediaEntries).contains(entries.count)
    else { return nil }
    var media: Set<CallMedia> = []
    for index in 0..<entries.count {
      guard case .string(let name) = entries.opt(index) else { return nil }
      if let known = CallMedia(rawValue: name) { media.insert(known) }
    }
    return media.contains(.audio) ? media : nil
  }

  private static func mediaArray(_ media: Set<CallMedia>) -> JSONArray {
    var names = [CallMedia.audio.rawValue]
    if media.contains(.video) { names.append(CallMedia.video.rawValue) }
    return JSONArray(names)
  }
}
