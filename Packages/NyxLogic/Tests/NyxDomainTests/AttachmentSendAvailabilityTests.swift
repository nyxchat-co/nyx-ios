import NyxProtocol
import Testing

@testable import NyxDomain

/// The composer's attach control and mic depend on the conversation alone: available in a direct
/// chat, a group and the note to self, hidden in a closed conversation, and in a whistle thread
/// that goes by its organisation's record.
struct AttachmentSendAvailabilityTests {
  private static let our = "did:peer:2.Ez6LSpSelf"
  private static let peer = "did:peer:2.Ez6LSpAlice"
  private static let other = "did:peer:2.Ez6LSpMark"

  private typealias Availability = AttachmentSendAvailability

  private func supported(_ receive: Set<AttachmentKind>, maxBytes: Int64 = 1_000)
    -> PeerAttachmentSupport
  {
    .supported(receive: receive, maxBytes: maxBytes)
  }

  private func direct() -> Conversation {
    Conversation(
      id: "conversation-1",
      name: nil,
      participants: [
        Participant(
          userId: Self.our, displayName: "Current User", avatarUrl: nil, role: .owner, joinedAt: 0,
          isCurrentUser: true),
        Participant(
          userId: Self.peer, displayName: "Alice Johnson", avatarUrl: nil, role: .member,
          joinedAt: 0, isCurrentUser: false),
      ],
      lastMessage: nil,
      unreadCount: 0,
      isPinned: false,
      createdAt: 0,
      updatedAt: 0,
      type: .direct,
      status: .active,
      avatarUrl: nil
    )
  }

  private func group() -> Conversation {
    var group = direct()
    group.name = "Release crew"
    group.type = .group
    group.participants.append(
      Participant(
        userId: Self.other, displayName: "Mark Anderson", avatarUrl: nil, role: .member,
        joinedAt: 0, isCurrentUser: false))
    return group
  }

  private func whistle() -> Conversation {
    var whistle = direct()
    whistle.name = "Nyx Demo Desk"
    whistle.type = .whistle
    return whistle
  }

  private func with(
    _ conversation: Conversation, type: ConversationType? = nil, status: ConversationStatus? = nil
  ) -> Conversation {
    var changed = conversation
    if let type { changed.type = type }
    if let status { changed.status = status }
    return changed
  }

  @Test("should be available in a direct chat, a group and the note to self")
  func availableInEveryChat() {
    for conversation in [direct(), group(), with(direct(), type: .noteToSelf)] {
      #expect(Availability.of(conversation) == .available)
    }
  }

  @Test("should hide the control in a whistle thread, a closed conversation and without one")
  func hidden() {
    #expect(Availability.of(whistle()) == .hidden)
    #expect(Availability.of(with(direct(), status: .closed)) == .hidden)
    #expect(Availability.of(nil) == .hidden)
  }

  // MARK: Whistle threads

  @Test(
    "should hide both controls in a whistle thread while its record is unknown, absent or lists no attachments"
  )
  func whistleWithoutRecord() {
    let records: [PeerAttachmentSupport?] = [nil, .unknown, .unsupported]
    for support in records {
      #expect(
        Availability.ofWhistle(whistle(), support: support) == .hidden,
        "\(String(describing: support))")
      #expect(
        Availability.ofWhistle(whistle(), support: support, kinds: Availability.voiceKinds)
          == .hidden, "\(String(describing: support))")
    }
  }

  @Test("should open each whistle control only for the kinds the record receives")
  func whistleKinds() {
    let images = supported([.image], maxBytes: 2_097_152)
    let voice = supported([.voice], maxBytes: 2_097_152)
    let video = supported([.video], maxBytes: 2_097_152)

    #expect(Availability.ofWhistle(whistle(), support: images) == .available)
    #expect(
      Availability.ofWhistle(whistle(), support: images, kinds: Availability.voiceKinds) == .hidden)
    #expect(Availability.ofWhistle(whistle(), support: voice) == .hidden)
    #expect(
      Availability.ofWhistle(whistle(), support: voice, kinds: Availability.voiceKinds)
        == .available)
    // A record that takes only video opens nothing: a source never sends one
    #expect(Availability.ofWhistle(whistle(), support: video) == .hidden)
  }

  @Test("should hide the whistle controls until the thread is active, and outside whistle threads")
  func whistleNotActive() {
    let all = supported(Set(AttachmentKind.allCases), maxBytes: 2_097_152)

    #expect(Availability.ofWhistle(with(whistle(), status: .pending), support: all) == .hidden)
    #expect(Availability.ofWhistle(with(whistle(), status: .closed), support: all) == .hidden)
    #expect(Availability.ofWhistle(direct(), support: all) == .hidden)
    #expect(Availability.ofWhistle(nil, support: all) == .hidden)
  }

  @Test("should offer in a whistle thread each received kind a source sends, and never video")
  func offersInWhistle() {
    let all = supported(Set(AttachmentKind.allCases), maxBytes: 2_097_152)
    let files = supported([.file], maxBytes: 2_097_152)

    #expect(Availability.offersInWhistle(.image, in: whistle(), support: all))
    #expect(Availability.offersInWhistle(.file, in: whistle(), support: all))
    #expect(Availability.offersInWhistle(.voice, in: whistle(), support: all))
    #expect(!Availability.offersInWhistle(.video, in: whistle(), support: all))
    #expect(!Availability.offersInWhistle(.image, in: whistle(), support: files))
    #expect(Availability.offersInWhistle(.file, in: whistle(), support: files))
  }

  @Test("should keep the kinds of each control as Android sends them")
  func kindSets() {
    #expect(Availability.sentKinds == [.image, .video, .file])
    #expect(Availability.voiceKinds == [.voice])
    #expect(Availability.whistleKinds == [.image, .voice, .file])
  }
}
