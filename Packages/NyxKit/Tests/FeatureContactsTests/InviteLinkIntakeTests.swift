import NyxDomain
import NyxProtocol
import Testing

@testable import FeatureContacts

/// What `InviteLinkIntake` makes of a link: the port of the `InviteLinkIntakeTest` class of
/// nyx-android's `InviteLinkIntakeTest.kt`, with its names. The link is the text of the URL where
/// Android takes an `Intent`, so the case of an intent that is no VIEW has the link's absence.
/// The `InviteLinkActivityTest` class is the activity run for real and has no counterpart; the
/// entry that replaces it is in `InviteLinkEntryTests`.
struct InviteLinkIntakeTests {
  private let store = PendingInviteStore()
  private let verifyLinks = PendingVerifyLinkStore()
  private var intake: InviteLinkIntake { InviteLinkIntake(store: store, verifyLinks: verifyLinks) }
  private let qr =
    #"{"did":"did:peer:2.EzScannedContact","nonce":"9f86d081884c7d659a2feaa0c55ad015","name":"Bojana"}"#

  @Test("a good link offers its code")
  func goodLinkOffersItsCode() async {
    let outcome = intake.accept(InviteLinkCodec.encode(qr))

    #expect(outcome == .accepted)
    #expect(await store.waiting == qr)
  }

  @Test("a bad link is refused and the store stays empty")
  func badLinkIsRefused() async {
    #expect(intake.accept("https://evil.example/i#abc") == .refused)
    #expect(intake.accept("https://\(InviteLinkCodec.inviteHost)/i#%%%") == .refused)
    #expect(intake.accept(nil) == .refused)
    #expect(await store.waiting == nil)
    #expect(await firstWaiting(in: verifyLinks) == nil)
  }

  @Test("a verification link is parked as it came, for its sheet, and no invite is offered")
  func verificationLinkIsParked() async {
    let link = VerifyLinkCodec.encode(mine: "did:peer:2.EzMine", theirs: "did:peer:2.EzTheirs")

    #expect(intake.accept(link) == .accepted)

    #expect(await firstWaiting(in: verifyLinks) == link)
    #expect(await store.waiting == nil)
    #expect(intake.accept("https://\(InviteLinkCodec.inviteHost)/v#abc") == .refused)
  }

  private func firstWaiting(in store: PendingVerifyLinkStore) async -> String? {
    for await link in store.awaiting { return link }
    return nil
  }
}
