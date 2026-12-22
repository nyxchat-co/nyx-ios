import NyxFoundation
import Testing

@testable import NyxDomain

/// `PendingConnection`: the QR code's TTL, the longer life of a recorded accept, and the sender a
/// recorded accept binds the nonce to.
struct PendingConnectionTests {
  private static let qrTTL: Int64 = 24 * 60 * 60 * 1_000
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
    #expect(AppConstants.Invite.pendingConnectionTTL.milliseconds == Self.qrTTL)
    #expect(AppConstants.Invite.unconfirmedAcceptTTL.milliseconds == Self.acceptTTL)
  }

  @Test("should expire a QR code only once more than its TTL has passed")
  func qrExpiry() {
    let connection = pending()

    #expect(!connection.isExpired(now: Self.createdAt))
    #expect(!connection.isExpired(now: Self.createdAt + Self.qrTTL))
    #expect(connection.isExpired(now: Self.createdAt + Self.qrTTL + 1))
    #expect(connection.isLive(now: Self.createdAt + Self.qrTTL))
    #expect(!connection.isLive(now: Self.createdAt + Self.qrTTL + 1))
  }

  @Test("should keep a recorded accept live for its own TTL from when it was recorded")
  func acceptLife() {
    let acceptedAt = Self.createdAt + Self.qrTTL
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

  @Test("should let the accepted sender finish past the QR code's TTL, and nobody else")
  func expiredFor() {
    let connection = pending(acceptedSenderDid: "did:bob", acceptedAt: Self.createdAt)
    let pastQR = Self.createdAt + Self.qrTTL + 1

    #expect(!connection.isExpiredFor("did:bob", now: pastQR))
    #expect(connection.isExpiredFor("did:carol", now: pastQR))
    #expect(!connection.isExpiredFor("did:carol", now: Self.createdAt))
    #expect(connection.isExpiredFor("did:bob", now: Self.createdAt + Self.acceptTTL + 1))
    #expect(pending().isExpiredFor("did:bob", now: pastQR))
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
