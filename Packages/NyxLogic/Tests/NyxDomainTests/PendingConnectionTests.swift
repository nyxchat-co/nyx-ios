import NyxFoundation
import Testing

@testable import NyxDomain

/// `PendingConnection`: how long a QR code can be answered and accepted, the longer life of a recorded accept, and the sender a
/// recorded accept binds the nonce to.
struct PendingConnectionTests {
  private static let day: Int64 = 24 * 60 * 60 * 1_000
  private static let requestTTL: Int64 = 8 * day
  private static let acceptTTL: Int64 = 30 * 24 * 60 * 60 * 1_000
  private static let createdAt: Int64 = 1_700_000_000_000

  private func pending(
    acceptedSenderDid: String? = nil, acceptedAt: Int64? = nil, myPairwiseDid: String = "did:mine"
  ) -> PendingConnection {
    PendingConnection(
      myPairwiseDid: myPairwiseDid,
      myServerDid: "did:server",
      nonce: "nonce",
      contactName: "Alice",
      createdAt: Self.createdAt,
      acceptedSenderDid: acceptedSenderDid,
      acceptedSenderName: acceptedSenderDid == nil ? nil : "Bob",
      acceptedAt: acceptedAt
    )
  }

  @Test("should take its TTLs from the invite constants, in milliseconds")
  func ttls() {
    #expect(AppConstants.Invite.pendingConnectionTTL.milliseconds == Self.day)
    #expect(AppConstants.Invite.pendingRequestTTL.milliseconds == Self.requestTTL)
    #expect(AppConstants.Invite.unconfirmedAcceptTTL.milliseconds == Self.acceptTTL)
  }

  @Test("should answer a QR code while its key lives and accept its request for eight days")
  func qrExpiry() {
    let connection = pending()

    #expect(connection.answeredUntil == Self.createdAt + 26 * 60 * 60 * 1_000)
    #expect(!connection.isExpired(now: Self.createdAt))
    #expect(!connection.isExpired(now: Self.createdAt + Self.requestTTL))
    #expect(connection.isExpired(now: Self.createdAt + Self.requestTTL + 1))
    #expect(connection.isLive(now: Self.createdAt + Self.requestTTL))
    #expect(!connection.isLive(now: Self.createdAt + Self.requestTTL + 1))
  }

  @Test("should keep a recorded accept live for its own TTL from when it was recorded")
  func acceptLife() {
    let acceptedAt = Self.createdAt + Self.requestTTL
    let connection = pending(acceptedSenderDid: "did:bob", acceptedAt: acceptedAt)

    #expect(connection.hasLiveAccept(now: acceptedAt + Self.acceptTTL))
    #expect(!connection.hasLiveAccept(now: acceptedAt + Self.acceptTTL + 1))
    #expect(connection.isLive(now: acceptedAt + Self.acceptTTL))
    #expect(!connection.isLive(now: acceptedAt + Self.acceptTTL + 1))
  }

  @Test("should count a recorded accept without acceptedAt from createdAt")
  func acceptWithoutTime() {
    let connection = pending(acceptedSenderDid: "did:bob")

    #expect(connection.hasLiveAccept(now: Self.createdAt + Self.acceptTTL))
    #expect(!connection.hasLiveAccept(now: Self.createdAt + Self.acceptTTL + 1))
  }

  @Test("should hold no live accept while none is recorded")
  func noAccept() {
    #expect(!pending().hasLiveAccept(now: Self.createdAt))
    #expect(!pending(acceptedAt: Self.createdAt).hasLiveAccept(now: Self.createdAt))
  }

  @Test("should let the accepted sender finish past the record's own time, and nobody else")
  func expiredFor() {
    let connection = pending(acceptedSenderDid: "did:bob", acceptedAt: Self.createdAt)
    let pastRecord = Self.createdAt + Self.requestTTL + 1

    #expect(!connection.isExpiredFor("did:bob", now: pastRecord))
    #expect(connection.isExpiredFor("did:carol", now: pastRecord))
    #expect(!connection.isExpiredFor("did:carol", now: Self.createdAt))
    #expect(connection.isExpiredFor("did:bob", now: Self.createdAt + Self.acceptTTL + 1))
    #expect(pending().isExpiredFor("did:bob", now: pastRecord))
    #expect(!pending().isExpiredFor("did:bob", now: Self.createdAt))
  }

  @Test("should match only the pairwise DID it was minted for, and never a blank one")
  func invitedDid() {
    #expect(pending().matchesInvitedDid("did:mine"))
    #expect(!pending().matchesInvitedDid("did:other"))
    #expect(!pending(myPairwiseDid: "").matchesInvitedDid(""))
    #expect(!pending(myPairwiseDid: " \t").matchesInvitedDid(" \t"))
    #expect(!pending(myPairwiseDid: "\u{A0}").matchesInvitedDid("\u{A0}"))
  }

  @Test("should bind the nonce to the accepted sender once an accept is recorded")
  func anotherSender() {
    let connection = pending(acceptedSenderDid: "did:bob")

    #expect(connection.isAcceptedForAnotherSender("did:carol"))
    #expect(!connection.isAcceptedForAnotherSender("did:bob"))
    #expect(!pending().isAcceptedForAnotherSender("did:carol"))
  }
}
