import Foundation
import NyxProtocol
import Testing

@testable import NyxDomain

struct LinkRulesTests {
  private static let keys = InviteKeys(
    ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32), caps: 1,
    kh: Data(repeating: 3, count: 32))

  private static func code(level: PrivacyLevel = .standard, did: String = "did:peer:new")
    -> LinkCode
  {
    LinkCode(
      did: did, nonce: String(repeating: "ab", count: 16), level: level, platform: "ios",
      keys: keys)
  }

  @Test("a link code reads back as written, and a code of another kind or shape is refused")
  func codecRoundTrip() throws {
    let code = Self.code(level: .tor)
    let text = LinkCodec.encode(code)
    #expect(LinkCodec.parse(text) == code)
    #expect(LinkCodec.isLink(text))
    #expect(LinkCodec.parse(text.replacingOccurrences(of: "\"link\"", with: "\"invite\"")) == nil)
    #expect(!LinkCodec.isLink("{\"kind\":\"invite\"}"))
    #expect(LinkCodec.parse(text.replacingOccurrences(of: "did:peer:new", with: "x")) == nil)
  }

  @Test(
    "a link code's middle level is read under either app's name",
    arguments: [("tor", PrivacyLevel.tor), ("medium", .tor), ("TOR", nil)])
  func eitherName(name: String, level: PrivacyLevel?) {
    let text = LinkCodec.encode(Self.code(level: .tor))
      .replacingOccurrences(of: "\"medium\"", with: "\"\(name)\"")

    #expect(LinkCodec.parse(text)?.level == level)
  }

  @Test(
    "the first broken rule names the refusal",
    arguments: [
      (false, true, PrivacyLevel.standard, PrivacyLevel.standard, 0, LinkRefusal.notMain),
      (true, false, .standard, .standard, 0, .noSubscription),
      (true, true, .tor, .standard, 0, .levelBelow),
      (true, true, .standard, .standard, 4, .limit),
    ])
  func refusals(
    isMain: Bool, subscribed: Bool, account: PrivacyLevel, device: PrivacyLevel, linked: Int,
    expected: LinkRefusal
  ) {
    let peers = (0..<linked).map { "did:peer:l\($0)" }
    #expect(
      LinkRules.check(
        code: Self.code(level: device), accountLevel: account, isMain: isMain,
        subscribed: subscribed, linkedPeerDids: peers) == expected)
  }

  @Test("an account at Maximum links a device at Maximum and refuses one below it")
  func linksAtMaximum() {
    #expect(
      LinkRules.check(
        code: Self.code(level: .maximum), accountLevel: .maximum, isMain: true, subscribed: true,
        linkedPeerDids: []) == nil)
    #expect(
      LinkRules.check(
        code: Self.code(level: .tor), accountLevel: .maximum, isMain: true, subscribed: true,
        linkedPeerDids: []) == .levelBelow)
  }

  @Test("a device at or above the account level, under the limit, may be linked")
  func allowsALink() {
    #expect(
      LinkRules.check(
        code: Self.code(level: .tor), accountLevel: .standard, isMain: true, subscribed: true,
        linkedPeerDids: ["did:peer:a", "did:peer:b", "did:peer:c"]) == nil)
    #expect(
      LinkRules.check(
        code: Self.code(), accountLevel: .standard, isMain: true, subscribed: true,
        linkedPeerDids: ["did:peer:new"]) == .alreadyLinked)
  }

  @Test("chunks put the archive back together in order and drop strays")
  func chunks() {
    let archive = Data((0..<250).map { UInt8($0 % 256) })
    let chunks = SnapshotChunker.split(id: "s", archive: archive, chunkBytes: 100)
    #expect(chunks.map(\.seq) == [0, 1, 2])
    #expect(chunks.map(\.last) == [false, false, true])

    var assembler = SnapshotAssembler()
    #expect(assembler.take(chunks[1]) == .ignored)
    #expect(assembler.take(chunks[0]) == .progress)
    #expect(assembler.take(chunks[2]) == .ignored)
    #expect(assembler.take(chunks[1]) == .progress)
    #expect(assembler.take(chunks[2]) == .complete(archive))
  }

  @Test("a snapshot past the bound is dropped")
  func assemblerBound() {
    var assembler = SnapshotAssembler(maxBytes: 150)
    let chunks = SnapshotChunker.split(id: "s", archive: Data(count: 250), chunkBytes: 100)
    #expect(assembler.take(chunks[0]) == .progress)
    #expect(assembler.take(chunks[1]) == .ignored)
  }
}
