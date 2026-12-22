import Foundation
import Testing

@testable import NyxAppCore

#if DEBUG
  @MainActor
  struct InviteLinkDebugSchemeTests {
    @Test("the nyx invite link becomes the https one, fragment untouched")
    func rewritesInvite() {
      #expect(
        InviteLinkEntry.debugRewrite("nyx://invite/i#Ab-_9=%2F+x#y")
          == "https://invite.nyxchat.co/i#Ab-_9=%2F+x#y")
    }

    @Test(
      "any other nyx URL is rejected",
      arguments: [
        "nyx://other/i#abc", "nyx://invite/v#abc", "nyx://invite/i", "nyx://invite/i/x#abc",
      ])
    func rejectsOthers(link: String) {
      #expect(InviteLinkEntry.debugRewrite(link) == nil)
    }
  }
#endif

/// `{"did":"d","nonce":"n","name":"x"}` in base64url, the fragment of a link the codec takes.
private let invite = "eyJkaWQiOiJkIiwibm9uY2UiOiJuIiwibmFtZSI6IngifQ"

@MainActor
struct InviteLinkRoutingTests {
  @Test(
    "a tap on an invite link of the app's own domain goes in-app, nothing else does",
    arguments: [
      ("https://invite.nyxchat.co/i#\(invite)", true),
      ("https://invite.nyxchat.co/i?x=1#\(invite)", true),
      ("https://invite.nyxchat.co/i#abc", false), ("https://Invite.NyxChat.co/i#\(invite)", false),
      ("https://invite.nyxchat.co:8443/i#\(invite)", false),
      ("https://invite.nyxchat.co/i/abc", false),
      ("https://invite.nyxchat.co/v#\(invite)", false), ("https://invite.nyxchat.co/index", false),
      ("http://invite.nyxchat.co/i#\(invite)", false), ("https://example.org/i#\(invite)", false),
      ("https://invite.nyxchat.co.evil.com/i#\(invite)", false),
    ])
  func routesOnlyInviteLinks(link: String, inApp: Bool) throws {
    #expect(InviteLinkEntry.routesIntoApp(try #require(URL(string: link))) == inApp)
  }
}
