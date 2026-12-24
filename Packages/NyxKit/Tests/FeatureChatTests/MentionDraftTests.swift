import NyxDesignSystem
import NyxDomain
import NyxProtocol
import Testing

@testable import FeatureChat

/// The mentions of the composer's text: the `@` that opens the list, how a pick is written, and how
/// a mention follows the field as it is edited. And how a bubble draws what arrives.
struct MentionDraftTests {
  static let bob = GroupMember(name: "Bob Dylan", groupDid: "did:key:zB")
  static let ana = GroupMember(name: "Ana", groupDid: "did:key:zA")
  static let me = GroupMember(name: "Me", groupDid: "did:key:zMe")

  @Test(
    "the query is what follows the last @ at a word start, to the end of the field",
    arguments: [
      ("@", 0, ""), ("hi @bo", 3, "bo"), ("hi @Bob D", nil, nil), ("a @b @c", 5, "c"),
      ("mail a@b", nil, nil), ("hi @ x", nil, nil), ("hi @b\nx", nil, nil), ("hi", nil, nil),
      ("\u{1F44D}@x", 2, "x"),
    ] as [(String, Int?, String?)])
  func trigger(text: String, start: Int?, query: String?) {
    let found = MentionDraft.trigger(in: text)
    #expect(found?.start == start)
    #expect(found?.query == query)
  }

  @Test("an @ that already starts a picked mention opens nothing")
  func pickedMentionOpensNothing() {
    let bob = Mention(start: 3, len: 4, did: Self.bob.groupDid)

    #expect(MentionDraft.trigger(in: "hi @Bob", mentions: [bob]) == nil)
    #expect(MentionDraft.trigger(in: "hi @Bob", mentions: [])?.query == "Bob")
  }

  @Test("the list offers the members the query starts a name or a word of one of, never us")
  func suggestions() {
    let everyone = [Self.ana, Self.bob, Self.me]
    func names(_ query: String) -> [String] {
      MentionDraft.suggestions(everyone, ownDid: Self.me.groupDid, query: query).map(\.name)
    }

    #expect(names("") == ["Ana", "Bob Dylan"])
    #expect(names("an") == ["Ana"])
    #expect(names("dyl") == ["Bob Dylan"])
    #expect(names("x").isEmpty)
    #expect(
      MentionDraft.suggestions(
        [GroupMember(name: "  ", groupDid: "did:key:zN")], ownDid: nil, query: ""
      ).isEmpty)
  }

  @Test("a pick writes @Name and a space over the query and adds the mention")
  func picking() {
    let earlier = Mention(start: 0, len: 4, did: Self.ana.groupDid)

    let picked = MentionDraft.picking(
      Self.bob, startingAt: 5, in: "@Ana @bo", mentions: [earlier])

    #expect(picked.text == "@Ana @Bob Dylan ")
    #expect(picked.mentions == [earlier, Mention(start: 5, len: 10, did: Self.bob.groupDid)])
  }

  @Test("a member is offered by nickname too, and the pick writes the name the group knows")
  func pickingByNickname() {
    let mum = GroupMember(name: "Ana", groupDid: "did:key:zMum", nickname: "Mum")

    #expect(MentionDraft.suggestions([mum], ownDid: nil, query: "mu") == [mum])
    #expect(
      MentionDraft.picking(mum, startingAt: 3, in: "Hi @mu", mentions: []).text == "Hi @Ana ")
  }

  @Test("a mention keeps its place through edits around it and goes when an edit touches it")
  func following() {
    let text = "hi @Bob there"
    let bob = Mention(start: 3, len: 4, did: Self.bob.groupDid)

    #expect(
      MentionDraft.following([bob], from: text, to: "oh hi @Bob there") == [
        Mention(start: 6, len: 4, did: Self.bob.groupDid)
      ])
    #expect(MentionDraft.following([bob], from: text, to: "hi @Bob there!") == [bob])
    #expect(MentionDraft.following([bob], from: text, to: "hi @Bo there").isEmpty)
    #expect(MentionDraft.following([bob], from: text, to: "hi @Bobby there").isEmpty)
    #expect(MentionDraft.following([bob], from: text, to: "hi @Bob, there") == [bob])
    #expect(MentionDraft.following([bob], from: text, to: "").isEmpty)
  }

  @Test(
    "what is sent is moved past the whitespace cut from the front, and dropped if it no longer holds"
  )
  func sending() {
    let bob = Mention(start: 5, len: 4, did: Self.bob.groupDid)

    #expect(
      MentionDraft.forSending([bob], field: "  hi @Bob", trimmed: "hi @Bob")
        == [Mention(start: 3, len: 4, did: Self.bob.groupDid)])
    #expect(MentionDraft.forSending([bob], field: "  hi @Bob", trimmed: "hi Bob").isEmpty)
  }

  // MARK: What a bubble draws

  private static func row(_ mentions: [Mention], members: [GroupMember]) -> ChatRow.MessageRow? {
    let message = Message(
      id: "m1", conversationId: "g", senderId: "did:key:zA", content: "hi @Bob", timestamp: 1,
      status: .delivered, type: .text, mentions: mentions)
    let rows = buildChatRows(
      messages: [message], currentUserDid: "did:key:zMe",
      mentionableDids: Set(members.map { CodeUnitKey($0.groupDid) }))
    for case .message(let found) in rows { return found }
    return nil
  }

  @Test("a mention of a member the group lists is drawn, any other is plain text")
  func rowsKeepMembersOnly() {
    let bob = Mention(start: 3, len: 4, did: Self.bob.groupDid)

    #expect(Self.row([bob], members: [Self.bob])?.mentions == [bob])
    #expect(Self.row([bob], members: [Self.ana])?.mentions == [])
  }

  @Test("a range that does not fit the text is never drawn")
  func rowsRevalidate() {
    let stale = Mention(start: 5, len: 9, did: Self.bob.groupDid)

    #expect(Self.row([stale], members: [Self.bob])?.mentions == [])
  }

  @Test("a mention is underlined, wins over a link it overlaps and keeps markers out")
  func drawn() {
    let text = "*hi @bob.example.org*"
    let mention = Mention(start: 4, len: 16, did: Self.bob.groupDid)
    let links = MessageBodyText.linksOutside([mention], in: LinkDetector.links(text))

    let marked = MessageBodyText.marked(
      text, ranges: [], isCurrent: false, markFont: .body, color: NyxPalette.dark.content,
      links: links, mentions: [mention])

    #expect(links.isEmpty)
    #expect(String(marked.characters) == "hi @bob.example.org")
    let underlined = marked.runs.filter { $0.underlineStyle != nil }
    #expect(underlined.map { String(marked[$0.range].characters) } == ["@bob.example.org"])
    #expect(marked.runs.allSatisfy { $0.link == nil })
  }
}
