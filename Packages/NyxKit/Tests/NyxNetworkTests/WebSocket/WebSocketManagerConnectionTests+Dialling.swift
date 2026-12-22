import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The dial loop, the default network, the blocked or lost network, the app lock's deadline
/// check, inbound frames across a redial or a disconnect, and the inbound journal of
/// `WebSocketManagerConnectionTests`.
extension WebSocketManagerConnectionTests {
  static let packedDeliveryAck = "packed-delivery-ack"

  /// Answers every AUTH pack with `auth`, the attempt counted from 1, and every other pack with
  /// the probe.
  func answerAuthPacks(_ auth: @escaping @Sendable (Int) async throws -> MediatorPack) {
    let attempts = OSAllocatedUnfairLock(initialState: 0)
    fixture.packer.answer { call in
      guard call.openNavia else { return .packed(ManagerFixture.packedProbe) }
      let attempt = attempts.withLock { count in
        count += 1
        return count
      }
      return try await auth(attempt)
    }
  }

  /// How many AUTH packs failed so far: the AUTH is packed once a socket has its hello.
  var failedAuthPacks: Int { fixture.logCount("AUTH could not be packed") }

  @Test(
    "no log line of a failed DID generation or AUTH pack carries a DID, Navia's text or a throwable"
  )
  func noLogLineOfAFailedDidGenerationOrAuthPack() async throws {
    // Given Navia fails the mediator DID with text naming a DID, and on a second manager the
    // AUTH pack, each naming a DID
    fixture.navia.failGeneration(
      with: DidCommError.DidGenerationError(
        message: "DID generation error: resolver for \(ManagerFixture.socketDID)"))
    let packing = ManagerFixture()
    packing.packer.answer { _ in
      throw DidCommError.PackingError(
        message: "Packing error: unknown recipient \(ManagerFixture.socketDID)")
    }

    // When one dial meets each failure: the DID before the dial, the AUTH once the hello is in
    let generating = fixture.manager()
    generating.connect()
    try await fixture.waitForLog("Error generating DID")
    let packer = packing.manager()
    packer.connect()
    try await packing.waitForDials(1)
    packing.openWithHello(packing.socketA)
    try await packing.waitForLog("AUTH could not be packed")

    // Then each failure is logged by type only
    #expect(fixture.sink.messages(at: .error).contains("Error generating DID (DidGenerationError)"))
    #expect(
      packing.sink.messages(at: .error).contains("AUTH could not be packed (PackingError)"))
    for line in fixture.sink.messages + packing.sink.messages {
      #expect(!line.contains("did:"), "\(line) carries a DID")
      #expect(!line.contains("resolver") && !line.contains("unknown recipient"), "\(line)")
    }
    generating.disconnect()
    packer.disconnect()
  }

  @Test("a socket failure is logged by type only, never its text")
  func socketFailureIsLoggedByTypeOnly() async throws {
    // Given a connected socket
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)

    // When the transport reports the failure, as it reduces it: by domain and code, whatever the
    // text of the error says
    let failure = NSError(
      domain: NSURLErrorDomain, code: -1005,
      userInfo: [NSLocalizedDescriptionKey: "connect to mediator.example/10.0.0.7 failed"])
    socketA.emit(
      .failed(reason: URLSessionWebSocketTransport.reason(of: failure, doing: "read")))
    try await fixture.waitForLog("WEBSOCKET FAILURE")

    // Then
    let errors = fixture.sink.messages(at: .error)
    #expect(errors.contains("WEBSOCKET FAILURE - Error: read: URLError -1005"), "\(errors)")
    #expect(
      fixture.sink.messages.allSatisfy {
        !$0.contains("mediator.example") && !$0.contains("10.0.0.7")
      })
    manager.disconnect()
  }

  /// The delivery `stubDelivery` stubs reached the handler once, as `handled` recorded it, was
  /// admitted to the journal once, and had an ACK naming its delivery id packed. Empty ACKs, the
  /// liveness probe's, are left out.
  func expectDeliveryApplied(
    _ handled: Timeline, sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    func ackedIDs() -> [String] {
      fixture.ifOpenPacks.compactMap { $0.optJSONObject("body")?.optJSONArray("ids") }
        .filter { $0.count > 0 }.map { $0.optString(0) }
    }
    try #require(
      await waitUntil { !ackedIDs().isEmpty }, "no delivery ACK packed",
      sourceLocation: sourceLocation)
    #expect(
      handled.events.map { (try? JSONObject(parsing: $0))?.optString("id") } == [
        "delivery-message-id"
      ], sourceLocation: sourceLocation)
    #expect(fixture.journal.admitted.count == 1, sourceLocation: sourceLocation)
    #expect(ackedIDs() == ["delivery-1"], sourceLocation: sourceLocation)
  }

  // MARK: - The dial loop

  @Test("should not dial again when disconnect cancels a reconnect mid-pack")
  func disconnectMidPack() async throws {
    // Given - the reconnect's AUTH pack takes 10 s
    let clock = fixture.clock
    answerAuthPacks { attempt in
      if attempt > 1 { try await clock.sleep(for: .seconds(10)) }
      return .packed(ManagerFixture.packedAuth)
    }
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)

    // When - socket A drops, the reconnect dials socket B after 1 s and starts packing its AUTH
    // on B's hello, and the user logs out half a second into the pack
    socketA.emit(.failed(reason: "connection reset"))
    try await fixture.waitForReconnectScheduled(1)
    fixture.clock.advance(by: .milliseconds(1_001))
    try await fixture.waitForDials(2)
    fixture.openWithHello(socketB)
    try #require(await waitUntil { fixture.authPacks.count == 2 })
    fixture.clock.advance(by: .milliseconds(500))
    manager.disconnect()
    fixture.clock.advance(by: .seconds(60))

    // Then - the cancelled pack writes no AUTH, dials nothing and schedules nothing
    #expect(fixture.connecting.dials == 2)
    #expect(!socketB.sent.contains(ManagerFixture.packedAuth))
    #expect(fixture.clock.sleeperCount == 0)
  }

  @Test("should dial on foreground while the retry after a failed pack waits in backoff")
  func foregroundDuringTheRetryBackoff() async throws {
    // Given - a reconnect whose AUTH pack failed on its socket's hello, with the connection still
    // wanted and no socket. The dial loop is now waiting out its backoff.
    answerAuthPacks { attempt in
      if attempt == 2 { throw TestFailure("Navia store busy") }
      return .packed(ManagerFixture.packedAuth)
    }
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)
    socketA.emit(.failed(reason: "connection reset"))
    try await fixture.waitForReconnectScheduled(1)
    fixture.clock.advance(by: .milliseconds(1_001))
    try await fixture.waitForDials(2)
    fixture.openWithHello(socketB)
    try #require(await waitUntil { failedAuthPacks == 1 })
    try await fixture.waitForReconnectScheduled(2)
    #expect(fixture.connecting.dials == 2)

    // When - the app comes back to the foreground
    manager.checkLiveness()

    // Then - it dials at once, and only once
    try await fixture.waitForDials(3)
    fixture.clock.advance(by: .seconds(60))
    #expect(fixture.connecting.dials == 3)
  }

  @Test("should leave a dial that is still preparing alone on a network change and on foreground")
  func preparingDialLeftAlone() async throws {
    // Given - the first dial after login, whose socket DID takes 2 s to generate: the AUTH is
    // planned before the socket is dialled. There is no socket yet, and no dial waiting in
    // backoff.
    let clock = fixture.clock
    fixture.navia.holdGeneration { try await clock.sleep(for: .seconds(2)) }
    let manager = fixture.manager()
    manager.connect()
    manager.onDefaultNetworkChanged(1)
    try await fixture.waitForSleepers(2)

    // When - the network change settles, and the app comes to the foreground, mid-preparation
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)
    try await fixture.waitForLog(
      "Default network changed with no socket - a dial is already under way")
    manager.checkLiveness()
    try await fixture.waitForLog("Foreground with no socket - a dial is already under way")

    // Then - the preparation runs to its end and dials, with no second DID generated
    fixture.clock.advance(by: .seconds(1))
    try await fixture.waitForDials(1)
    #expect(fixture.navia.generated == 1)

    fixture.clock.advance(by: .seconds(60))
    #expect(fixture.connecting.dials == 1)
    #expect(fixture.navia.generated == 1)
  }

  @Test("should reset the backoff when the foreground finds a dial already preparing")
  func foregroundResetsTheBackoffOfAPreparingDial() async throws {
    // Given - the socket DID cannot be generated three times, so the backoff has grown to 4 s,
    // and the fourth attempt takes 2 s to generate it and fails as well
    let clock = fixture.clock
    let attempts = OSAllocatedUnfairLock(initialState: 0)
    fixture.navia.holdGeneration {
      let attempt = attempts.withLock { count in
        count += 1
        return count
      }
      switch attempt {
      case 1, 2, 3: throw TestFailure("Navia store busy")
      case 4:
        try await clock.sleep(for: .seconds(2))
        throw TestFailure("Navia store busy")
      default: return
      }
    }
    let manager = fixture.manager()
    manager.connect()
    for (step, attempt) in [(Duration.milliseconds(1_001), 2), (.seconds(2), 3), (.seconds(4), 4)] {
      try #require(await waitUntil { fixture.navia.generated == attempt - 1 })
      try await fixture.waitForSleepers(1)
      fixture.clock.advance(by: step)
    }
    try #require(await waitUntil { fixture.navia.generated == 4 })
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: .milliseconds(499))
    #expect(fixture.connecting.dials == 0)

    // When - the app comes to the foreground while that fourth attempt is preparing
    manager.checkLiveness()
    try await fixture.waitForLog("Foreground with no socket - a dial is already under way")

    // Then - the attempt is left to finish, and once it fails the retry comes after the base 1 s,
    // not after the 8 s the outage had built up
    fixture.clock.advance(by: .milliseconds(1_501))
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: .seconds(1))
    try await fixture.waitForDials(1)
    #expect(fixture.navia.generated == 5)
  }

  @Test("should reconnect when a socket fails before its dial has finished")
  func socketFailsBeforeTheDialFinished() async throws {
    // Given - socket A fails at once, as when the mediator refuses the connection: its failure is
    // waiting before the dial that opens it has returned
    socketA.emit(.failed(reason: "connection refused"))
    let manager = fixture.manager()

    // When
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: .milliseconds(1_001))

    // Then - the failure scheduled a reconnect instead of taking the finished dial for a pending
    // one
    try await fixture.waitForDials(2)
  }

  @Test("should not step the backoff from a connection that a newer one replaced")
  func replacedDialStepsNoBackoff() async throws {
    // Given - socket A dropped. The reconnect's socket B fails to pack its AUTH, and while it
    // fails a lock and re-login replace that connection and start a new dial with the backoff
    // reset. The new socket's AUTH pack fails as well.
    let manager = fixture.manager()
    answerAuthPacks { attempt in
      switch attempt {
      case 2:
        manager.disconnect()
        manager.connect()
        throw TestFailure("Navia store busy")
      case 3: throw TestFailure("Navia store busy")
      default: return .packed(ManagerFixture.packedAuth)
      }
    }
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)
    socketA.emit(.failed(reason: "connection reset"))

    // When - both failed attempts run, 1 s after the drop
    try await fixture.waitForReconnectScheduled(1)
    fixture.clock.advance(by: .milliseconds(1_001))
    try await fixture.waitForDials(2)
    fixture.openWithHello(socketB)
    try await fixture.waitForDials(3)
    fixture.openWithHello(fixture.connecting.socket(2))
    try #require(await waitUntil { failedAuthPacks == 2 })
    try await fixture.waitForReconnectScheduled(2)
    #expect(fixture.connecting.dials == 3)

    // Then - the new dial retries after the first backoff step, 1 s, not 2 s
    fixture.clock.advance(by: .seconds(1))
    try await fixture.waitForDials(4)
  }

  // MARK: - The default network

  @Test("should redial once onto a new default network after a burst of changes")
  func burstOfNetworkChanges() async throws {
    // Given - socket A was dialled and authenticated on network 1
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.onDefaultNetworkChanged(1)
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)
    try #require(await waitUntil { manager.activeJobCount == 1 })
    #expect(socketA.closes.isEmpty)

    // When - a handover reports a burst of defaults within the debounce, ending on network 2
    manager.onDefaultNetworkChanged(2)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: .milliseconds(300))
    manager.onDefaultNetworkChanged(3)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: .milliseconds(300))
    manager.onDefaultNetworkChanged(2)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)

    // Then - socket A is closed once and one new socket is dialled
    try await fixture.waitForDials(2)
    #expect(socketA.closeReasons == ["Default network changed"])
    #expect(socketA.closes == [1000])
    #expect(!manager.isConnected)

    fixture.clock.advance(by: .seconds(60))
    #expect(socketA.closeReasons == ["Default network changed"])
    #expect(fixture.connecting.dials == 2)
  }

  @Test("should not redial when the default network is the one the socket was dialled on")
  func networkFlipsBack() async throws {
    // Given - socket A was dialled and authenticated on network 1
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.onDefaultNetworkChanged(1)
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)

    // When - the default flips to network 2 and back to 1 within the debounce
    manager.onDefaultNetworkChanged(2)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: .milliseconds(300))
    manager.onDefaultNetworkChanged(1)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: .seconds(60))
    try #require(await waitUntil { manager.activeJobCount == 1 })

    // Then
    #expect(socketA.closes.isEmpty)
    #expect(!socketA.cancelled)
    #expect(fixture.connecting.dials == 1)
    #expect(manager.isConnected)
  }

  @Test(
    "should not redial when the new default network is lost within the debounce and the socket's network returns"
  )
  func newDefaultLostWithinTheDebounce() async throws {
    // Given - socket A was dialled and authenticated on network 1
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.onDefaultNetworkChanged(1)
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)

    // When - network 2 becomes the default and is lost again before the debounce ends
    manager.onDefaultNetworkChanged(2)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: .milliseconds(500))
    manager.onDefaultNetworkChanged(nil)

    // Then - socket A, dialled on network 1 rather than the network lost, is left alone
    #expect(!socketA.cancelled)
    #expect(manager.isConnected)

    // When - the system reports network 1 as the default right after the loss
    manager.onDefaultNetworkChanged(1)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: .seconds(60))
    try #require(await waitUntil { manager.activeJobCount == 1 })

    // Then - nothing is redialled: socket A is on the default network again
    #expect(socketA.closes.isEmpty)
    #expect(!socketA.cancelled)
    #expect(fixture.connecting.dials == 1)
    #expect(manager.isConnected)
  }

  @Test(
    "should cancel at once a socket dialled before any default network was known when the first one is lost"
  )
  func lossOfTheFirstNetwork() async throws {
    // Given - socket A was dialled before any default network was reported, and network 1 is
    // reported but lost again before its change settles, so socket A has no network on record
    let manager = try await fixture.authenticatedManager()
    manager.onDefaultNetworkChanged(1)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: .milliseconds(500))

    // When
    manager.onDefaultNetworkChanged(nil)

    // Then - socket A most likely ran on the network lost, so it is cancelled at once
    #expect(socketA.cancelled)
    #expect(!manager.isConnected)
    try await fixture.waitForLog("No usable network - dial paused until one is reported")
    fixture.clock.advance(by: .seconds(60))
    #expect(fixture.connecting.dials == 1)
  }

  @Test("should dial nothing once disconnect lands inside the network-change debounce")
  func disconnectInsideTheDebounce() async throws {
    // Given - socket A was dialled and authenticated on network 1, and a handover makes network 2
    // the default
    fixture.mediatorDIDs.did = ManagerFixture.socketDID
    let manager = fixture.manager()
    manager.onDefaultNetworkChanged(1)
    manager.connect()
    try await fixture.waitForDials(1)
    try await fixture.openAndAuthenticate(socketA, manager)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)
    try #require(await waitUntil { manager.activeJobCount == 1 })
    manager.onDefaultNetworkChanged(2)
    try await fixture.waitForSleepers(2)

    // When - the session is torn down before the change settles, and long after
    fixture.clock.advance(by: Self.debounce / 2)
    manager.disconnect()
    fixture.clock.advance(by: .seconds(60))

    // Then - socket A was closed once, by disconnect(), and never cancelled
    #expect(socketA.closes == [1000])
    #expect(socketA.closeReasons == ["Client disconnect"])
    #expect(!socketA.cancelled)

    // ...and no dial followed: no socket, and not even an AUTH pack after the one for A
    #expect(fixture.connecting.dials == 1)
    #expect(fixture.authPacks.count == 1)
    #expect(!manager.isConnected)
  }

  @Test("should dial at once when a default network returns during backoff")
  func networkReturnsDuringBackoff() async throws {
    // Given - two drops in a row, so the next attempt waits 2 s
    let manager = fixture.manager()
    manager.connect()
    try await fixture.waitForDials(1)
    socketA.emit(.failed(reason: "connection reset"))
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: .milliseconds(1_001))
    try await fixture.waitForDials(2)
    socketB.emit(.failed(reason: "network unreachable"))
    try await fixture.waitForSleepers(1)

    // When - a default network comes back
    manager.onDefaultNetworkChanged(2)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)

    // Then - it dials once the debounce ends, ahead of the 2 s backoff
    try await fixture.waitForDials(3)

    // ...and the backoff it replaced dials nothing more
    fixture.clock.advance(by: .seconds(60))
    #expect(fixture.connecting.dials == 3)
  }

  @Test(
    "should redial on a handover a socket dialled before any default network was reported")
  func handoverOfASocketWithNoNetwork() async throws {
    // Given - socket A was dialled before the first default network was reported, as when a
    // backoff dial fires just as the device regains a network
    let manager = try await fixture.authenticatedManager()

    // When - network 1, the one the socket runs on, is reported
    manager.onDefaultNetworkChanged(1)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)
    try #require(await waitUntil { manager.activeJobCount == 1 })

    // Then - the socket is kept
    #expect(socketA.closes.isEmpty)
    #expect(fixture.connecting.dials == 1)

    // When - a handover makes network 2 the default
    manager.onDefaultNetworkChanged(2)
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: Self.debounce + Self.oneMillisecond)

    // Then - the socket left on network 1 is closed and redialled
    try await fixture.waitForDials(2)
    #expect(socketA.closeReasons == ["Default network changed"])
  }

  @Test("with no privacy level chosen connect dials nothing, and it dials once the level is chosen")
  func noDialBeforeTheLevelIsChosen() async throws {
    // Given - an account whose onboarding has not asked for a level
    let fixture = ManagerFixture(
      routeStore: MediatorRouteStore(preferences: InMemoryAutoDownloadPreferences()))
    let manager = fixture.manager()

    // When - the app asks to connect
    manager.connect()
    try await fixture.waitForLog("No privacy level chosen")

    // Then - nothing was dialled
    #expect(fixture.connecting.dials == 0)

    // When - the level is chosen and the app asks again
    _ = fixture.routeStore.chooseInitialLevel(.standard)
    manager.connect()

    // Then - the socket is dialled
    try await fixture.waitForDials(1)
  }
}
