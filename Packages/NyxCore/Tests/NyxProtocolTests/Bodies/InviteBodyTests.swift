import Testing

@testable import NyxProtocol

/// `InviteBody`: the body-level cases of nyx-android's `ProcessIncomingInvitationUseCaseTest`,
/// under its test names and with its JSON (`inviteJson`), which `body_invite.json` holds.
/// `ProcessInviteAcceptUseCase` reads an `invite-accept` by the same rules; its test has no
/// body-level case.
struct InviteBodyTests {
  static let nonce = "9f86d081884c7d659a2feaa0c55ad015"

  @Test("should accept an INVITE that matches a pending connection we created")
  func readsTheInvite() {
    #expect(InviteBody.decode(inviteBody()) == InviteBody(nonce: Self.nonce, name: "Bojana"))
  }

  @Test("should bound the attacker supplied sender name")
  func boundsTheName() throws {
    // `ime` is attacker-controlled text that gets rendered in the accept modal: truncated, not
    // rejected, as an over-long name is a display problem, not an identity problem
    let invite = try #require(
      InviteBody.decode(inviteBody(senderName: String(repeating: "n", count: 200))))

    #expect(invite.name.utf16.count == 64)
  }

  @Test("should fall back to Unknown when the INVITE carries no sender name")
  func fallsBackToUnknown() throws {
    #expect(try #require(InviteBody.decode(inviteBody(senderName: "   "))).name == "Unknown")
    #expect(try #require(InviteBody.decode(["nonce": .string(Self.nonce)])).name == "Unknown")
  }

  @Test("should report an error when the INVITE has no nonce")
  func refusesAnInviteWithoutNonce() {
    #expect(InviteBody.decode(inviteBody(nonce: "")) == nil)
    #expect(InviteBody.decode(inviteBody(nonce: " \u{A0}")) == nil)
  }

  @Test("should report an error when the INVITE has no body")
  func refusesAnInviteWithoutBody() {
    #expect(InviteBody.decode(nil) == nil)
    #expect(InviteBody.decode("not an object") == nil)
  }

  @Test("cuts a long name to 64 UTF-16 units, as Kotlin's take(64) does")
  func cutsTheNameInUTF16Units() throws {
    let emoji = try #require(
      InviteBody.decode(inviteBody(senderName: String(repeating: "😀", count: 40))))

    #expect(emoji.name == String(repeating: "😀", count: 32))
  }

  @Test("sends nonce and ime, in that order, as the fixture holds them")
  func encodesTheInvite() throws {
    let body = InviteBody(nonce: Self.nonce, name: "Bojana").encoded()

    #expect(body.compactText == (try fixtureText("body_invite.json")))
    #expect(
      InviteBody.decode(.object(try fixtureObject("body_invite.json")))
        == InviteBody(nonce: Self.nonce, name: "Bojana"))
  }

  @Test("names the DIDComm types of the invitation and its answer")
  func namesTheTypes() {
    #expect(DIDCommType.invite.rawValue == "https://didcomm.org/navia/1.0/invite")
    #expect(DIDCommType.inviteAccept.rawValue == "https://didcomm.org/navia/1.0/invite-accept")
  }

  private func inviteBody(nonce: String = InviteBodyTests.nonce, senderName: String = "Bojana")
    -> JSONValue
  {
    ["nonce": .string(nonce), "ime": .string(senderName)]
  }
}
