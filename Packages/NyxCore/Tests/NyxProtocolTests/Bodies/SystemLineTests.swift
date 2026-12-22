import Testing

@testable import NyxProtocol

/// The `SYSTEM` message content of a timer change and the `chat-timer` frame it travels as:
/// nyx-android's `SystemLineCodecTest` and the frame `ControlWire` builds.
struct SystemLineTests {
  @Test("writes a timer line as k, secs and the setter, and reads it back")
  func writesAndReadsATimerLine() {
    let content = SystemLineCodec.timerContent(secs: 3_600, byDid: "did:peer:2.Ez6LSpAlice")

    #expect(content == #"{"k":"timer","secs":3600,"by":"did:peer:2.Ez6LSpAlice"}"#)
    #expect(
      SystemLineCodec.decode(content)
        == .timerChanged(secs: 3_600, byDid: "did:peer:2.Ez6LSpAlice"))
  }

  @Test("writes no setter for a change learned from a message")
  func writesNoSetter() {
    let content = SystemLineCodec.timerContent(secs: 0, byDid: nil)

    #expect(content == #"{"k":"timer","secs":0}"#)
    #expect(SystemLineCodec.decode(content) == .timerChanged(secs: 0, byDid: nil))
  }

  @Test("writes a restored-device line as k and did, and reads it back")
  func writesARestoredLine() {
    let content = SystemLineCodec.restoredContent(did: "did:key:zBob")

    #expect(content == #"{"k":"restored","did":"did:key:zBob"}"#)
    #expect(SystemLineCodec.decode(content) == .deviceRestored(did: "did:key:zBob"))
    #expect(SystemLineCodec.decode(#"{"k":"restored"}"#) == nil)
  }

  @Test("reads plain text and codes this build does not know as no line")
  func readsNoLine() {
    #expect(SystemLineCodec.decode("Messages are end-to-end encrypted") == nil)
    #expect(SystemLineCodec.decode("") == nil)
    #expect(SystemLineCodec.decode("{") == nil)
    #expect(SystemLineCodec.decode(#"{"k":"other","secs":5}"#) == nil)
    #expect(SystemLineCodec.decode(#"{"secs":5}"#) == nil)
    #expect(SystemLineCodec.decode(#"{"k":"timer"}"#) == nil)
    #expect(SystemLineCodec.decode(#"{"k":"timer","secs":-1}"#) == nil)
    #expect(SystemLineCodec.decode(#"{"k":"timer","secs":"60"}"#) == nil)
    #expect(SystemLineCodec.decode(#"{"k":"timer","secs":2147483648}"#) == nil)
  }

  @Test("writes a member line as k, ev, did and, for a removal only, by")
  func writesAMemberLine() {
    #expect(
      SystemLineCodec.memberContent(event: .joined, memberDid: "did:key:zBob", byDid: nil)
        == #"{"k":"member","ev":"joined","did":"did:key:zBob"}"#)
    #expect(
      SystemLineCodec.memberContent(event: .left, memberDid: "did:key:zBob", byDid: "did:key:zAda")
        == #"{"k":"member","ev":"left","did":"did:key:zBob"}"#)
    #expect(
      SystemLineCodec.memberContent(
        event: .removed, memberDid: "did:key:zBob", byDid: "did:key:zAda")
        == #"{"k":"member","ev":"removed","did":"did:key:zBob","by":"did:key:zAda"}"#)
  }

  @Test("reads back each member line")
  func readsMemberLines() {
    for (event, by) in [
      (MemberEvent.joined, String?.none), (.left, nil), (.removed, "did:key:zAda"),
    ] {
      let content = SystemLineCodec.memberContent(
        event: event, memberDid: "did:key:zBob", byDid: by)
      #expect(
        SystemLineCodec.decode(content)
          == .memberChanged(event: event, memberDid: "did:key:zBob", byDid: by))
    }
  }

  @Test("reads no line for a member code that is incomplete or unknown")
  func readsNoMemberLine() {
    #expect(SystemLineCodec.decode(#"{"k":"member","ev":"joined"}"#) == nil)
    #expect(SystemLineCodec.decode(#"{"k":"member","ev":"joined","did":""}"#) == nil)
    #expect(SystemLineCodec.decode(#"{"k":"member","ev":"joined","did":"  "}"#) == nil)
    #expect(SystemLineCodec.decode(#"{"k":"member","ev":"joined","did":5}"#) == nil)
    #expect(SystemLineCodec.decode(#"{"k":"member","ev":"promoted","did":"did:key:zBob"}"#) == nil)
    #expect(SystemLineCodec.decode(#"{"k":"member","did":"did:key:zBob"}"#) == nil)
    #expect(SystemLineCodec.decode(#"{"k":"member","ev":"removed","did":"did:key:zBob"}"#) == nil)
    #expect(
      SystemLineCodec.decode(#"{"k":"member","ev":"removed","did":"did:key:zBob","by":" "}"#)
        == nil)
  }

  @Test("describes a member line without any DID")
  func describesAMemberLineWithoutDids() {
    let line = SystemLine.memberChanged(
      event: .removed, memberDid: "did:key:zBob", byDid: "did:key:zAda")

    #expect(line.description == "MemberChanged(event=removed, byKnown=true)")
    #expect(!line.description.contains("Bob"))
    #expect(!line.description.contains("Ada"))
  }

  @Test("describes a line without the setter's DID")
  func describesWithoutTheDid() {
    let line = SystemLine.timerChanged(secs: 60, byDid: "did:peer:2.Ez6LSpAlice")

    #expect(line.description == "TimerChanged(secs=60, byKnown=true)")
    #expect(!line.description.contains("Alice"))
  }

  @Test("builds a chat-timer frame under the id it is given, with the timer as its body")
  func buildsAChatTimerFrame() throws {
    let text = ChatTimerCodec.frameOf(
      ChatTimer(secs: 300, rev: 7), from: "did:peer:2.Ez6LSpSelf", to: "did:peer:2.Ez6LSpAlice",
      id: "frame-1")

    let frame = try JSONObject(parsing: text)
    #expect(frame.optString("id") == "frame-1")
    #expect(frame.optString("type") == DIDCommType.chatTimer.rawValue)
    #expect(frame.optString("from") == "did:peer:2.Ez6LSpSelf")
    #expect(frame.optJSONArray("to")?.opt(0)?.stringValue == "did:peer:2.Ez6LSpAlice")
    #expect(frame.optJSONArray("to")?.count == 1)
    #expect(ChatTimerCodec.ofFrame(frame.opt("body")) == ChatTimer(secs: 300, rev: 7))
  }

  @Test("gives each chat-timer frame an id of its own by default")
  func freshFrameIds() throws {
    func id() throws -> String {
      let text = ChatTimerCodec.frameOf(ChatTimer(secs: 0, rev: 1), from: "a", to: "b")
      return try JSONObject(parsing: text).optString("id")
    }

    let first = try id()
    let second = try id()
    #expect(!first.isEmpty)
    #expect(first != second)
  }
}

struct NameLineTests {
  @Test("writes and reads the name lines")
  func namesLines() {
    let name = SystemLineCodec.nameContent(did: "did:key:zAda", was: "Ada", now: "Ada L")
    let group = SystemLineCodec.groupNameContent(byDid: "did:key:zAda", now: "Family")

    #expect(name == #"{"k":"name","did":"did:key:zAda","was":"Ada","now":"Ada L"}"#)
    #expect(group == #"{"k":"gname","by":"did:key:zAda","now":"Family"}"#)
    #expect(
      SystemLineCodec.decode(name) == .nameChanged(did: "did:key:zAda", was: "Ada", now: "Ada L"))
    #expect(SystemLineCodec.decode(group) == .groupRenamed(byDid: "did:key:zAda", now: "Family"))
  }

  @Test("reads a name line without its parts as no line")
  func readsNoLine() {
    for content in [
      #"{"k":"name","did":"did:key:zAda","now":"Ada"}"#,
      #"{"k":"name","did":"","was":"","now":"A"}"#,
      #"{"k":"name","did":"did:key:zAda","was":"","now":" "}"#, #"{"k":"gname","now":"Family"}"#,
      #"{"k":"gname","by":"did:key:zAda","now":""}"#,
    ] {
      #expect(SystemLineCodec.decode(content) == nil, "\(content)")
    }
  }
}
