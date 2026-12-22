import NyxDesignSystem
import NyxDomain
import NyxProtocol
import Testing

@testable import FeatureChat

/// Where the composer's voice recording is, and which voice note plays after the one that ended.
/// nyx-android's `VoiceCaptureTest` and `NextVoiceNoteTest`.
struct VoiceCaptureTests {
  @Test(
    "should move on only where an event applies, and let every event end it",
    arguments: [
      (VoiceCapture.idle, VoiceEvent.press, VoiceCapture.held),
      (.held, .press, .held),
      (.locked, .press, .locked),
      (.held, .lock, .locked),
      (.idle, .lock, .idle),
      (.paused, .lock, .paused),
      (.locked, .pause, .paused),
      (.held, .pause, .held),
      (.idle, .pause, .idle),
      (.paused, .resume, .locked),
      (.locked, .resume, .locked),
      (.held, .resume, .held),
      (.idle, .end, .idle),
      (.held, .end, .idle),
      (.locked, .end, .idle),
      (.paused, .end, .idle),
    ])
  func transitions(from: VoiceCapture, event: VoiceEvent, to: VoiceCapture) {
    #expect(from.after(event) == to)
  }

  @Test("should call a locked or paused recording hands-free, and a held one not")
  func handsFree() {
    #expect(!VoiceCapture.idle.isLocked && !VoiceCapture.held.isLocked)
    #expect(VoiceCapture.locked.isLocked && VoiceCapture.paused.isLocked)
  }
}

struct NextVoiceNoteTests {
  private static let me = "did:me"
  private static let alice = "did:alice"

  @Test("should play the next message when it is a single voice note that is here")
  func playsNext() {
    let messages = [
      Self.note("a", from: Self.alice, .available),
      Self.note("b", from: Self.alice, .available),
    ]

    #expect(nextVoiceNote(in: messages, after: "a-item", ownDid: Self.me)?.id == "b-item")
  }

  @Test("should play a note of ours that is uploaded, and chain on through a run of them")
  func playsOurUploaded() {
    let messages = [
      Self.note("a", from: Self.alice, .available),
      Self.note("b", from: Self.me, .uploaded),
      Self.note("c", from: Self.alice, .available),
    ]

    #expect(nextVoiceNote(in: messages, after: "a-item", ownDid: Self.me)?.id == "b-item")
    #expect(nextVoiceNote(in: messages, after: "b-item", ownDid: Self.me) == nil)
  }

  @Test(
    "should stop at anything but a voice note that is ready to play",
    arguments: [
      Self.message("b", from: Self.alice, content: "text", attachments: []),
      Self.note("b", from: Self.alice, .remote),
      Self.note("b", from: Self.alice, .downloading),
      Self.note("b", from: Self.alice, .expired),
      Self.note("b", from: Self.alice, .corrupt),
      Self.note("b", from: Self.me, .failed),
      Self.message(
        "b", from: Self.alice, content: "",
        attachments: [
          Self.item("b-1", .voice, .available), Self.item("b-2", .voice, .available),
        ]),
      Self.message(
        "b", from: Self.alice, content: "", attachments: [Self.item("b-1", .image, .available)]),
    ])
  func stops(next: Message) {
    let messages = [Self.note("a", from: Self.alice, .available), next]

    #expect(nextVoiceNote(in: messages, after: "a-item", ownDid: Self.me) == nil)
  }

  @Test("should stop at the end of the list, at a note of ours and at one the list does not hold")
  func stopsAtTheEnds() {
    let messages = [
      Self.note("a", from: Self.me, .uploaded),
      Self.note("b", from: Self.alice, .available),
    ]

    #expect(nextVoiceNote(in: messages, after: "b-item", ownDid: Self.me) == nil)
    #expect(nextVoiceNote(in: messages, after: "a-item", ownDid: Self.me) == nil)
    #expect(nextVoiceNote(in: messages, after: "gone", ownDid: Self.me) == nil)
  }

  private static func note(_ id: String, from sender: String, _ state: TransferState) -> Message {
    message(id, from: sender, content: "", attachments: [item("\(id)-item", .voice, state)])
  }

  private static func message(
    _ id: String, from sender: String, content: String, attachments: [NyxDomain.Attachment]
  ) -> Message {
    Message(
      id: id, conversationId: "c", senderId: sender, content: content, timestamp: 0,
      status: .delivered, type: .text, attachments: attachments)
  }

  private static func item(_ id: String, _ kind: AttachmentKind, _ state: TransferState)
    -> NyxDomain.Attachment
  {
    NyxDomain.Attachment(
      id: id, index: 0, kind: kind, mediaType: kind == .voice ? "audio/mp4" : "image/jpeg",
      sniffedType: nil, filename: nil, size: 1_000, width: nil, height: nil, durationMs: 3_000,
      transferState: state, transferredBytes: 0, peerFetchState: nil)
  }
}
