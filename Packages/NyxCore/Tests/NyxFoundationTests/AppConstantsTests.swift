import Testing

@testable import NyxFoundation

/// `AppConstants` against the values of nyx-android's `AppConstants.kt`, typed from that file: a
/// time as its `_MS` value in milliseconds (or its `_SECONDS` value), the rest as written there.
struct AppConstantsTests {
  private func ms(_ milliseconds: Int64) -> Duration { .milliseconds(milliseconds) }

  @Test("Security matches Android")
  func security() {
    typealias Security = AppConstants.Security
    #expect(Security.pinLength == 6)
    #expect(Security.maxPinAttempts == 5)
    #expect(Security.appLockTimeout == ms(60_000))
    #expect(Security.appLockDeadlineRecheck == ms(5_000))
    #expect(Security.LockoutDurations.first == ms(60_000))
    #expect(Security.LockoutDurations.second == ms(300_000))
    #expect(Security.LockoutDurations.third == ms(1_800_000))
    #expect(Security.LockoutDurations.fourth == ms(3_600_000))
    #expect(Security.LockoutDurations.final == ms(86_400_000))
  }

  @Test("Network matches Android")
  func network() {
    typealias Network = AppConstants.Network
    #expect(Network.connectTimeout == .seconds(30))
    #expect(Network.readTimeout == .seconds(30))
    #expect(Network.writeTimeout == .seconds(30))
    #expect(Network.certificateWarningDays == 30)
    #expect(Network.maxCertificatePins == 2)
    #expect(Network.certificatePinLength == 51)
    #expect(Network.certificatePinLength == "sha256/".count + 44)
    // NetworkModule's pingInterval(30, TimeUnit.SECONDS)
    #expect(Network.pingInterval == .seconds(30))
  }

  @Test("Mediator matches Android")
  func mediator() {
    typealias Mediator = AppConstants.Mediator
    #expect(Mediator.authAckTimeout == ms(30_000))
    #expect(Mediator.controlReplyTimeout == ms(10_000))
    #expect(Mediator.helloTimeout == ms(10_000))
    #expect(Mediator.rateLimitHoldMax == ms(60_000))
    #expect(Mediator.rateLimitHoldDefault == ms(30_000))
    #expect(Mediator.rateLimitMaxHolds == 2)
    #expect(Mediator.updateRequiredProbeInterval == ms(30_000))
    #expect(Mediator.releaseProbeInterval == ms(300_000))
    #expect(Mediator.groupCopyChunkSize == 8)
    #expect(Mediator.attributePurge == ms(2_592_000_000))
    #expect(Mediator.readvertiseInterval == ms(86_400_000))
    #expect(Mediator.readvertiseJitter == ms(3_600_000))
  }

  @Test("The App Store page is built from the id, and there is none without one")
  func update() {
    typealias Update = AppConstants.Update
    #expect(Update.appStoreURL(forID: "") == nil)
    #expect(
      Update.appStoreURL(forID: "1234567890")?.absoluteString
        == "https://apps.apple.com/app/id1234567890")
  }

  @Test("The app knows its own App Store page, without which nobody is offered an update")
  func ownAppStorePage() {
    #expect(
      AppConstants.Update.appStoreURL?.absoluteString
        == "https://apps.apple.com/app/id6847590228")
  }

  @Test("WebSocket matches Android")
  func webSocket() {
    typealias WebSocket = AppConstants.WebSocket
    // WebSocketManager's BASE_RECONNECT_DELAY_MS and MAX_RECONNECT_DELAY_MS
    #expect(WebSocket.baseReconnectDelay == ms(1_000))
    #expect(WebSocket.maxReconnectDelay == ms(30_000))
    // 5/4 of navia-server's 4 MiB MAX_MESSAGE_SIZE (DEPLOYMENT.md: 5 242 880 bytes)
    #expect(WebSocket.maxInboundFrameBytes == 5_242_880)
    #expect(WebSocket.maxInboundFrameBytes == (4 << 20) / 4 * 5)
    #expect(WebSocket.sendWaitForAuth == ms(10_000))
    #expect(WebSocket.sendWaitForAuth == AppConstants.Mediator.authAckTimeout / 3)
    #expect(WebSocket.livenessProbeTimeout == ms(10_000))
    #expect(WebSocket.sendConfirmTimeout == ms(10_000))
    #expect(WebSocket.maxFrameBytes == 786_432)
    #expect(WebSocket.livenessProbeMinBackground == ms(45_000))
    #expect(WebSocket.networkChangeRedialDebounce == ms(1_000))
    #expect(WebSocket.sessionCloseInboundWait == ms(5_000))
    #expect(WebSocket.clockFaultSkew == ms(82_800_000))
    #expect(WebSocket.clockMovedAfterAuth == ms(3_600_000))
    #expect(WebSocket.maxTransientUnpackAttempts == 3)
    #expect(WebSocket.storeProbeCategory == "nyx-store-probe")
    #expect(WebSocket.storeProbeKey == "sentinel")
    #expect(WebSocket.unpackAttemptsCapacity == 1_000)
    #expect(WebSocket.inboxJournalRetention == ms(2_678_400_000))
    #expect(WebSocket.inboxJournalPruneSettle == ms(300_000))
    #expect(WebSocket.inboxJournalPruneInterval == ms(86_400_000))
    #expect(WebSocket.inboxMaxHandlerAttempts == 5)
  }

  @Test("Invite matches Android")
  func invite() {
    typealias Invite = AppConstants.Invite
    #expect(Invite.pendingConnectionTTL == ms(86_400_000))
    #expect(Invite.inviteKeyTTL == ms(93_600_000))
    #expect(Invite.pendingRequestTTL == ms(691_200_000))
    #expect(Invite.unconfirmedAcceptTTL == ms(2_592_000_000))
    #expect(Invite.unconfirmedAcceptRetryDelay == ms(30_000))
    #expect(Invite.nonceHexLength == 32)
    #expect(Invite.maxQRNameLength == 64)
    #expect(Invite.didPeerPrefix == "did:peer:")
  }

  @Test("Ratchet matches Android")
  func ratchet() {
    typealias Ratchet = AppConstants.Ratchet
    #expect(Ratchet.maxSessionsPerPair == 4)
    #expect(Ratchet.initFailedMinInterval == ms(600_000))
    #expect(Ratchet.initMaxAge == ms(2_592_000_000))
    #expect(Ratchet.maxHeldInits == 64)
    #expect(Ratchet.heldInitTTL == ms(600_000))
    #expect(Ratchet.maxResendPerPeer == 500)
    #expect(Ratchet.resendMinInterval == ms(600_000))
    #expect(Ratchet.resendMaxAge == ms(2_592_000_000))
  }

  @Test("Group, Attachments, Validation, Retry and UI match Android")
  func others() {
    #expect(AppConstants.Group.maxRosterEntries == 256)
    #expect(AppConstants.Group.maxPendingRemovalsPerMember == 64)
    #expect(AppConstants.Group.maxPendingRemovalsFromNonMembers == 16)
    #expect(AppConstants.Group.maxMembers == 100)
    #expect(AppConstants.Attachments.blobRetention == ms(2_592_000_000))
    #expect(AppConstants.Attachments.replayWindow == ms(2_592_000_000 - 86_400_000))
    #expect(AppConstants.Validation.minDisplayNameLength == 2)
    #expect(AppConstants.Validation.maxDisplayNameLength == 25)
    #expect(AppConstants.Validation.maxNicknameLength == 50)
    #expect(AppConstants.Validation.maxMessageLength == 1_000)
    #expect(AppConstants.Retry.initialDelay == ms(1_000))
    #expect(AppConstants.Retry.maxDelay == ms(10_000))
    #expect(AppConstants.UI.countdownInterval == ms(1_000))
    #expect(AppConstants.UI.biometricSecondTryDelay == ms(1_500))
    #expect(AppConstants.Logging.performanceThreshold == ms(1_000))
  }
}
