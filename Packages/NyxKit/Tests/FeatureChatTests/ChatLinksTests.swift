import Foundation
import NyxDesignSystem
import NyxProtocol
import Testing

@testable import FeatureChat

/// What a tap on a link does and what leaves the app: `LinkOpener`, `LinkTapAction`, `LinkTag`, and
/// the text a bubble builds from its links and the search marks. The port of nyx-android's
/// `LinkTextUiTest`, read at the types that decide where Android reads the semantics tree and
/// feeds touches to a Compose node; the long press that copies is a context menu here, which
/// `LinkUITests` drives on the running app.
struct ChatLinksTests {
  @Test("only http and https with a host are opened, in any case")
  func onlyWebLinksAreOpened() {
    #expect(
      LinkOpener.urlToOpen("https://example.org/a")?.absoluteString == "https://example.org/a")
    #expect(LinkOpener.urlToOpen("HTTP://example.org") != nil)
    for refused in [
      "file:///etc/hosts", "javascript:alert(1)", "tel:+381", "mailto:a@b.c", "nyx-link:0",
      "https://", "https:///a", "example.org", "", "not a url",
    ] {
      #expect(LinkOpener.urlToOpen(refused) == nil, "\(refused)")
    }
  }

  @Test("a verification link is never opened from inside Nyx, whatever its spelling")
  func aVerificationLinkIsNeverOpened() {
    let link = VerifyLinkCodec.encode(mine: "did:peer:2.EzMine", theirs: "did:peer:2.EzTheirs")
    for spelling in [
      link, link.replacingOccurrences(of: "https://invite", with: "HTTPS://Invite"),
      link.replacingOccurrences(of: "https", with: "http"),
      " \(link) ", "https://invite.nyxchat.co/v#bad",
    ] {
      #expect(LinkOpener.urlToOpen(spelling) == nil, "\(spelling)")
    }
    #expect(LinkOpener.urlToOpen("https://invite.nyxchat.co/i#x") != nil)
  }

  @Test("a link opens the host it shows: a backslash before an @ does not hide another one")
  func aLinkOpensTheHostItShows() throws {
    let tricks = [
      "https://bank.com\\@evil.com/login", "https://bank.com\\@evil.com/",
      "http://bank.com\\@evil.com",
    ]
    for trick in tricks {
      #expect(LinkOpener.urlToOpen(trick) == nil, "\(trick)")
    }
    for link in [
      "https://example.org:8443/a?b=c#d", "https://User@Example.ORG/a", "https://[::1]:80/a",
      "https://bank.com/a\\b",
    ] {
      let url = try #require(LinkOpener.urlToOpen(link), "\(link)")
      #expect(url.host?.lowercased() == LinkDetector.hostOf(link).lowercased(), "\(link)")
    }
  }

  @Test("a link opens at once in a chat and asks first in a whistle thread")
  func aWhistleLinkAsksFirst() {
    #expect(LinkTapAction.of("https://a.b", confirmsLinks: false) == .open("https://a.b"))
    #expect(LinkTapAction.of("https://a.b", confirmsLinks: true) == .confirm("https://a.b"))
  }

  @Test("a link asks in a whistle thread, over Tor and until the conversation is known")
  func whenALinkAsks() {
    func confirms(_ whistle: Bool, _ loaded: Bool, _ tor: Bool) -> Bool {
      LinkTapAction.confirmsLinks(isWhistle: whistle, isConversationLoaded: loaded, torForAll: tor)
    }
    #expect(confirms(true, true, false))
    #expect(confirms(false, false, false))
    #expect(confirms(false, true, true))
    #expect(!confirms(false, true, false))
  }

  @Test("a tag carries the index of its link and no other URL is one")
  func aTagCarriesItsIndex() throws {
    let tag = try #require(LinkTag.url(index: 3))

    #expect(LinkTag.index(of: tag) == 3)
    for foreign in ["https://example.org", "nyx-link:x", "nyx-link:-1", "nyx-link:", "other:1"] {
      let url = try #require(URL(string: foreign))
      #expect(LinkTag.index(of: url) == nil, "\(foreign)")
    }
  }

  @Test("a tap resolves to the address of the text's own link, and a stranger's tag is dropped")
  func aTapResolvesAgainstTheTextsLinks() throws {
    let links = LinkDetector.links("a https://one.example/a b https://two.example/b")

    #expect(
      LinkTag.address(of: try #require(LinkTag.url(index: 1)), in: links) == "https://two.example/b"
    )
    #expect(LinkTag.address(of: try #require(LinkTag.url(index: 2)), in: links) == nil)
    #expect(
      LinkTag.address(of: try #require(URL(string: "https://evil.example")), in: links) == nil)
  }

  @Test("a row with exactly one link offers the copy action, a row with two does not")
  func theCopyActionIsOfferedOnce() {
    #expect(
      LinkTag.onlyLink(in: LinkDetector.links("see https://example.org/a"))?.url
        == "https://example.org/a")
    #expect(
      LinkTag.onlyLink(in: LinkDetector.links("https://a.example/ https://b.example/")) == nil)
    #expect(LinkTag.onlyLink(in: LinkDetector.links("no links")) == nil)
  }

  @Test("a link and a search mark share one text and the copy action is offered once")
  func aLinkAndASearchMarkShareOneText() {
    let text = "see https://example.org/a now"
    let links = LinkDetector.links(text)
    let ranges = ChatSearch.matchRanges(text, query: "now")

    let marked = MessageBodyText.marked(
      text, ranges: ranges, isCurrent: false, markFont: .body, color: NyxPalette.dark.content,
      links: links)

    #expect(String(marked.characters) == text)
    #expect(marked.runs.filter { $0.link != nil }.count == 1)
    let linked = marked.runs.first { $0.link != nil }
    #expect(linked.map { String(marked[$0.range].characters) } == "https://example.org/a")
    #expect(linked?.underlineStyle == .single)
    #expect(linked?.link.flatMap { LinkTag.index(of: $0) } == 0)
    // The system draws a link in the tint unless its run has a colour of its own
    #expect(linked?.foregroundColor != nil)
    let background = marked.runs.filter { $0.backgroundColor != nil }
    #expect(background.map { String(marked[$0.range].characters) } == ["now"])
    #expect(LinkTag.onlyLink(in: links)?.url == "https://example.org/a")
  }

  @Test("a tap opens the link by its tag, and a long press has the link's address to copy")
  func aTapOpensAndALongPressCopies() throws {
    let links = LinkDetector.links("see https://example.org/a now")

    // A tap reaches `onLinkClick` with the address of the link it is on; the copy of a long press
    // is offered for the same address, which is not what a tap opens
    #expect(
      LinkTag.address(of: try #require(LinkTag.url(index: 0)), in: links) == "https://example.org/a"
    )
    #expect(links.map(\.url) == ["https://example.org/a"])
    #expect(LinkOpener.urlToOpen("https://example.org/a") != nil)
  }

  @Test("a mark that overlaps a link is on both")
  func aMarkOverAlink() {
    let text = "https://example.org/abc"
    let marked = MessageBodyText.marked(
      text, ranges: [20..<23], isCurrent: true, markFont: .body, color: NyxPalette.dark.content,
      links: LinkDetector.links(text))

    let both = marked.runs.filter { $0.link != nil && $0.backgroundColor != nil }
    #expect(both.map { String(marked[$0.range].characters) } == ["abc"])
  }

  @Test("a link that starts inside a scalar is left as text")
  func aLinkInsideAScalarIsText() {
    let text = "\u{1F44D} x"
    let link = LinkDetector.TextLink(start: 1, end: 3, url: "https://x", shown: "x")

    let marked = MessageBodyText.marked(
      text, ranges: [], isCurrent: false, markFont: .body, color: NyxPalette.dark.content,
      links: [link])

    #expect(marked.runs.allSatisfy { $0.link == nil })
  }
}
