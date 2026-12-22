import Foundation
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The tests of `WebSocketManagerConnectionTests` on the database, built only after the PIN; the background rule.
extension WebSocketManagerConnectionTests {
  // MARK: - The database, built only after the PIN

  @Test("should build no database to construct, connect, fail a dial or check liveness")
  func noDatabaseBeforeAMessage() async throws {
    // Given - the AUTH pack fails on the first socket's hello, so the attempt goes back to the
    // dial loop
    answerAuthPacks { _ in throw TestFailure("pack failed") }
    let manager = fixture.manager()

    // When
    manager.connect()
    try await fixture.waitForDials(1)
    fixture.openWithHello(socketA)
    try #require(await waitUntil { failedAuthPacks == 1 })
    manager.checkLiveness(backgroundFor: nil)
    fixture.clock.advance(by: .seconds(5))

    // Then
    #expect(fixture.journalResolutions == 0)

    // The dial loop retries for as long as the connection is wanted; end it with the test
    manager.disconnect()
  }

  @Test("should reach the database for the first recorded message and for the prune")
  func databaseForTheFirstMessageAndThePrune() async throws {
    // Given - an authenticated socket: the AUTH ACK is transport only and writes no row
    let manager = try await fixture.authenticatedManager()
    #expect(fixture.journalResolutions == 0)
    let delivery = fixture.stubDelivery(unpack: .zero)
    manager.addMessageHandler(id: "handler") { _ in }

    // When - a chat message arrives
    socketA.emit(.text(delivery))
    try #require(await waitUntil { fixture.journal.admitted.count == 1 })

    // Then
    let afterDispatch = fixture.journalResolutions
    #expect(afterDispatch > 0, "the dispatch did not reach the database")

    // When - the connection settles
    try await fixture.waitForSleepers(1)
    fixture.clock.advance(by: AppConstants.WebSocket.inboxJournalPruneSettle)

    // Then
    try #require(await waitUntil { fixture.journal.cutoffs.count == 1 })
    #expect(fixture.journalResolutions > afterDispatch, "the prune did not reach the database")
  }

  // MARK: - The background rule

  @Test(
    "should not redial a socket lost in the background with no call engaged, however long the backoff runs"
  )
  func noRedialInTheBackground() async throws {
    // Given - an authenticated socket, and the app leaves the foreground
    let manager = try await fixture.authenticatedManager()
    fixture.foreground = false

    // When - the socket fails in the background, and ten minutes pass
    socketA.emit(.failed(reason: "connection reset"))
    try await fixture.waitForSleepers(2)
    fixture.clock.advance(by: .seconds(600))
    try await fixture.waitForLog("App in the background - dial paused until it returns")

    // Then - no attempt: no AUTH pack, no socket
    #expect(fixture.connecting.dials == 1)
    #expect(fixture.authPacks.count == 1)
    #expect(!manager.isConnected)
  }
}
