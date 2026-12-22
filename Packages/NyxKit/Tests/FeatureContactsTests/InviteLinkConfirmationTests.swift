import NyxTestSupport
import Testing

@testable import FeatureContacts
@testable import NyxDomain

/// The question the app asks for an invite link, with no screen or camera behind it.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct InviteLinkConfirmationTests {
  private let invite = #"{"did":"did:peer:2.EzScannedContact","nonce":"1","name":"Bojana"}"#
  private let store = PendingInviteStore()
  private let confirmation: InviteLinkConfirmation
  private let run = ConfirmationRun()

  init() {
    confirmation = InviteLinkConfirmation(pendingInvites: store, reportInvalid: {})
    run.follow(confirmation)
  }

  @Test("a link that waits is asked about, and cancel forgets it")
  func cancelClears() async {
    store.offer(invite)
    #expect(await waitUntil { confirmation.link == LinkConfirm(name: "Bojana") })

    confirmation.dismiss()

    #expect(confirmation.link == nil)
    #expect(!store.isWaiting)
  }

  @Test("the same link opened again after an answer is asked about again")
  func reOfferAsksAgain() async {
    store.offer(invite)
    #expect(await waitUntil { confirmation.link != nil })
    confirmation.dismiss()
    #expect(await waitUntil { confirmation.link == nil })

    store.offer(invite)

    #expect(await waitUntil { confirmation.link == LinkConfirm(name: "Bojana") })
  }
}
