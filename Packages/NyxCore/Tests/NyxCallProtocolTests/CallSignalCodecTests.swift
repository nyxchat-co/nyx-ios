import Testing

@testable import NyxCallProtocol
@testable import NyxProtocol

struct CallSignalCodecTests {
  private static let callId = "6f1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e"
  private static let sdp = "v=0\r\na=ice-ufrag:abcd\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"

  private func roundTrip(_ signal: CallSignal) throws -> CallSignal? {
    let encoded = try CallSignalCodec.encode(signal)
    return CallSignalCodec.decode(type: encoded.type, body: encoded.body)
  }

  @Test("every signal kind survives encode and decode")
  func roundTrips() throws {
    let candidate = CallCandidate(
      candidate: "candidate:1 1 udp 41885439 10.0.0.1 61234 typ relay raddr 0.0.0.0 rport 0",
      sdpMid: "0", sdpMLineIndex: 0)
    let payloads: [CallSignal.Payload] = [
      .offer(rev: 1, media: [.audio, .video], sdp: Self.sdp),
      .answer(rev: 1, media: [.audio], sdp: Self.sdp),
      .ice(ufrag: "abcd", candidates: [candidate], complete: true),
      .renegotiate(rev: 2, reason: .iceRestart, media: [.audio, .video], sdp: Self.sdp),
      .end(.glare),
      .screenShare(sharing: true),
      .screenShare(sharing: false),
      .ringing,
    ]
    for (index, payload) in payloads.enumerated() {
      let signal = CallSignal(callId: Self.callId, seq: Int64(index + 1), payload: payload)
      #expect(try roundTrip(signal) == signal)
    }
  }

  @Test("an offer's body carries exactly the members of the design, in order")
  func offerBody() throws {
    let signal = CallSignal(
      callId: Self.callId, seq: 1, payload: .offer(rev: 1, media: [.audio, .video], sdp: "v=0"))
    let body = try CallSignalCodec.encode(signal).body
    #expect(
      body
        == #"{"call_id":"\#(Self.callId)","seq":1,"rev":1,"media":["audio","video"],"sdp":"v=0"}"#
    )
  }

  @Test("an end carries only its reason")
  func endBody() throws {
    let signal = CallSignal(callId: Self.callId, seq: 9, payload: .end(.hangup))
    #expect(
      try CallSignalCodec.encode(signal).body
        == #"{"call_id":"\#(Self.callId)","seq":9,"reason":"hangup"}"#)
  }

  @Test("a screen share carries its flag and travels for 60 seconds")
  func screenShareBody() throws {
    let signal = CallSignal(callId: Self.callId, seq: 4, payload: .screenShare(sharing: true))
    #expect(
      try CallSignalCodec.encode(signal).body
        == #"{"call_id":"\#(Self.callId)","seq":4,"sharing":true}"#)
    #expect(signal.kind.type == "https://didcomm.org/navia-call/1.0/screen_share")
    #expect(signal.kind.relayTtlSeconds == CallConstants.shortTtlSeconds)
  }

  @Test("an unknown end reason reads as failed, unknown members are ignored")
  func unknownEndReason() {
    let body = #"{"call_id":"\#(Self.callId)","seq":3,"reason":"exploded","extra":1}"#
    let signal = CallSignalCodec.decode(type: CallSignal.Kind.end.type, body: body)
    #expect(signal?.payload == .end(.failed))
  }

  @Test("an end without a reason is a hang-up, an offer without media is audio")
  func lenientBodies() {
    let end = CallSignalCodec.decode(
      type: CallSignal.Kind.end.type, body: #"{"call_id":"\#(Self.callId)","seq":3}"#)
    #expect(end?.payload == .end(.hangup))
    let offer = CallSignalCodec.decode(
      type: CallSignal.Kind.offer.type,
      body: #"{"call_id":"\#(Self.callId)","seq":1,"rev":1,"sdp":"v=0"}"#)
    #expect(offer?.payload == .offer(rev: 1, media: [.audio], sdp: "v=0"))
  }

  @Test("an unknown renegotiate reason reads as an ICE restart")
  func unknownRenegotiateReason() {
    let body = #"{"call_id":"\#(Self.callId)","seq":2,"rev":2,"reason":"warp","sdp":"v=0"}"#
    let signal = CallSignalCodec.decode(type: CallSignal.Kind.renegotiate.type, body: body)
    #expect(
      signal?.payload == .renegotiate(rev: 2, reason: .iceRestart, media: [.audio], sdp: "v=0"))
  }

  @Test(
    "a body that nyx-android's parser drops is dropped too",
    arguments: [
      (CallSignal.Kind.offer, #""rev":2,"sdp":"v=0""#),
      (.offer, #""rev":1,"media":[],"sdp":"v=0""#),
      (.offer, #""rev":1,"media":["video"],"sdp":"v=0""#),
      (.offer, #""rev":1,"media":["hologram"],"sdp":"v=0""#),
      (.offer, #""rev":1,"media":["audio",7],"sdp":"v=0""#),
      (.offer, #""rev":1,"media":"audio","sdp":"v=0""#),
      (.offer, #""rev":1,"media":["audio","a","b","c","d","e","f","g","h"],"sdp":"v=0""#),
      (.renegotiate, #""rev":2,"sdp":"v=0""#),
      (.end, #""reason":7"#),
      (.screenShare, #""x":0"#),
      (.screenShare, #""sharing":null"#),
      (.screenShare, #""sharing":1"#),
      (.screenShare, #""sharing":"true""#),
      (.ice, #""ufrag":"abc","candidates":[{"candidate":"c","sdp_mid":"0","sdp_m_line_index":0}]"#),
      (.ice, #""ufrag":"ab cd","candidates":[{"candidate":"c","sdp_m_line_index":0}]"#),
      (.ice, #""ufrag":"abcd","candidates":[{"candidate":"c","sdp_mid":"0"}]"#),
      (.ice, #""ufrag":"abcd","candidates":[{"candidate":"c","sdp_m_line_index":64}]"#),
      (.ice, #""ufrag":"abcd","candidates":[{"candidate":"c","sdp_m_line_index":-1}]"#),
      (.ice, #""ufrag":"abcd","candidates":[{"candidate":"","sdp_m_line_index":0}]"#),
      (.ice, #""ufrag":"abcd","candidates":[{"candidate":"c","sdp_mid":"","sdp_m_line_index":0}]"#),
      (.ice, #""ufrag":"abcd","candidates":[{"candidate":"c","sdp_mid":5,"sdp_m_line_index":0}]"#),
      (.ice, #""ufrag":"abcd","candidates":[]"#),
      (.ice, #""ufrag":"abcd","candidates":[],"complete":"yes""#),
    ])
  func refusesWhatAndroidRefuses(kind: CallSignal.Kind, members: String) {
    let body = #"{"call_id":"\#(Self.callId)","seq":1,\#(members)}"#
    #expect(CallSignalCodec.decode(type: kind.type, body: body) == nil)
  }

  @Test("an ice batch with no candidate ends them, a mid of 32 characters is fine")
  func iceEdges() {
    let end = CallSignalCodec.decode(
      type: CallSignal.Kind.ice.type,
      body: #"{"call_id":"\#(Self.callId)","seq":4,"ufrag":"aB+/","candidates":[],"complete":true}"#
    )
    #expect(end?.payload == .ice(ufrag: "aB+/", candidates: [], complete: true))
    let mid = String(repeating: "m", count: 32)
    let one = CallSignalCodec.decode(
      type: CallSignal.Kind.ice.type,
      body:
        #"{"call_id":"\#(Self.callId)","seq":4,"ufrag":"abcd","candidates":[{"candidate":"c","sdp_mid":"\#(mid)","sdp_m_line_index":63}]}"#
    )
    #expect(
      one?.payload
        == .ice(
          ufrag: "abcd",
          candidates: [CallCandidate(candidate: "c", sdpMid: mid, sdpMLineIndex: 63)],
          complete: false))
  }

  @Test("a body may take 44 544 bytes, as on nyx-android, and not one more")
  func senderBudget() throws {
    #expect(CallConstants.senderMaxBodyBytes == 44_544)
    // Two bytes a character: 20 000 of them fit, 32 768 of them (the character limit) do not
    func offer(characters: Int) -> CallSignal {
      CallSignal(
        callId: Self.callId, seq: 1,
        payload: .offer(rev: 1, media: [.audio], sdp: String(repeating: "é", count: characters)))
    }
    #expect(try CallSignalCodec.encode(offer(characters: 20_000)).body.utf8.count < 44_544)
    #expect(throws: CallSignalCodec.EncodeError.overLimit) {
      try CallSignalCodec.encode(offer(characters: 32_768))
    }
  }

  @Test("a signal a receiver would drop is not encoded")
  func encodeIsStrict() {
    let weak = CallSignal(
      callId: Self.callId, seq: 1, payload: .ice(ufrag: "u", candidates: [], complete: true))
    #expect(throws: CallSignalCodec.EncodeError.invalid) { try CallSignalCodec.encode(weak) }
    let silent = CallSignal(
      callId: Self.callId, seq: 1, payload: .ice(ufrag: "abcd", candidates: [], complete: false))
    #expect(throws: CallSignalCodec.EncodeError.invalid) { try CallSignalCodec.encode(silent) }
  }

  @Test(
    "a body that breaks a rule of section 4.1 is refused",
    arguments: [
      #"{"call_id":"NOT-A-UUID","seq":1}"#,
      #"{"call_id":"6F1C2A7E-3B9D-4C51-9A0E-1D2F3B4C5D6E","seq":1}"#,
      #"{"call_id":"6f1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e","seq":0}"#,
      #"{"call_id":"6f1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e","seq":"1"}"#,
      #"{"call_id":"6f1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e"}"#,
      "[]",
    ])
  func refusesBadHeader(body: String) {
    #expect(CallSignalCodec.decode(type: CallSignal.Kind.ringing.type, body: body) == nil)
  }

  @Test("an sdp over 32768 characters is refused both ways")
  func sdpLimit() throws {
    let big = String(repeating: "a", count: CallConstants.maxSdpCharacters + 1)
    let signal = CallSignal(
      callId: Self.callId, seq: 1, payload: .offer(rev: 1, media: [.audio], sdp: big))
    #expect(throws: CallSignalCodec.EncodeError.overLimit) { try CallSignalCodec.encode(signal) }
    let body =
      #"{"call_id":"\#(Self.callId)","seq":1,"rev":1,"media":["audio"],"sdp":"\#(big)"}"#
    #expect(CallSignalCodec.decode(type: CallSignal.Kind.offer.type, body: body) == nil)
  }

  @Test("more than 16 candidates or a candidate over 512 characters is refused")
  func candidateLimits() throws {
    let one = CallCandidate(candidate: "candidate:x", sdpMid: "0", sdpMLineIndex: 0)
    let many = CallSignal(
      callId: Self.callId, seq: 1,
      payload: .ice(ufrag: "abcd", candidates: Array(repeating: one, count: 17), complete: false))
    #expect(throws: CallSignalCodec.EncodeError.overLimit) { try CallSignalCodec.encode(many) }
    let long = CallCandidate(
      candidate: String(repeating: "c", count: 513), sdpMid: nil, sdpMLineIndex: 0)
    let wide = CallSignal(
      callId: Self.callId, seq: 1,
      payload: .ice(ufrag: "abcd", candidates: [long], complete: false))
    #expect(throws: CallSignalCodec.EncodeError.overLimit) { try CallSignalCodec.encode(wide) }
  }

  @Test("the lower call id wins a glare")
  func glare() {
    let low = "00000000-0000-4000-8000-000000000000"
    let high = "ffffffff-ffff-4fff-8fff-ffffffffffff"
    #expect(CallId.loses(high, against: low))
    #expect(!CallId.loses(low, against: high))
    #expect(!CallId.loses(low, against: low))
  }

  @Test("a new call id is a lowercase UUID v4")
  func makeIsValid() {
    #expect(CallId.isValid(CallId.make()))
  }

  @Test("the relay ttl is 24 hours for an offer and an end and 60 seconds for the rest")
  func ttls() {
    #expect(CallSignal.Kind.offer.relayTtlSeconds == 86_400)
    #expect(CallSignal.Kind.end.relayTtlSeconds == 86_400)
    for kind in [CallSignal.Kind.answer, .ice, .renegotiate, .ringing] {
      #expect(kind.relayTtlSeconds == 60)
    }
  }
}
