import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// How the whistle links follow the socket session in `WebSocketInitializer`
/// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"): they start after
/// the handlers are in place and the inbox is replayed, they end before the socket is disconnected
/// and before any handler is removed. nyx-android's `WebSocketInitializerSessionTest`, whistle
/// cases.
@Suite(.timeLimit(.minutes(1)))
final class WebSocketInitializerWhistleSessionTests {
  private let fixture = InitializerFixture()
  private let initializer: WebSocketInitializer

  init() {
    initializer = fixture.makeInitializer()
    fixture.fakes.authStateManager.setSetupCompletedState(true)
  }

  deinit {
    initializer.cleanup()
  }

  @Test("should start the whistle links after the handlers are registered and the inbox replayed")
  func startsTheLinksAfterTheHandlers() async throws {
    // Given a session whose opening notes what the socket had been told by then
    let socket = fixture.socket
    let atOpen = OSAllocatedUnfairLock<[FakeWebSocketRepository.Call]>(initialState: [])
    fixture.fakes.whistleSession.probe(at: .opened) {
      atOpen.withLock { $0 = socket.calls }
    }

    // When
    try await fixture.fakes.signIn()
    initializer.start()
    try await fixture.waitFor("no connect") { fixture.socketCalls(.connect) >= 1 }

    // Then the links opened once, with every handler in and the inbox replayed, before the connect
    #expect(fixture.fakes.whistleSession.events == [.opened])
    let calls = atOpen.withLock { $0 }
    for id in InitializerFixture.handlerIds {
      #expect(calls.contains(.addMessageHandler(id: id)), "\(id) was not registered yet")
    }
    #expect(calls.contains(.replayInbox))
    #expect(!calls.contains(.connect))
  }

  @Test("reads the sessions of mailboxes for the life of the session, not of a connection")
  func readsMailboxSessions() async throws {
    let sessions = fixture.fakes.ratchetSessions
    try await fixture.fakes.signIn()
    initializer.start()
    // No connection of the main socket ever authenticates here
    try await fixture.waitFor("no reader") { sessions.mailboxReaders == 1 }

    try await fixture.fakes.signOut()
    try await fixture.waitFor("the reader did not end") { sessions.mailboxReaders == 0 }
  }

  @Test("should end the whistle links before it disconnects and before it removes a handler")
  func endsTheLinksBeforeTheDisconnect() async throws {
    // Given an open session, and a close that notes what the socket had been told by then
    let socket = fixture.socket
    let atClose = OSAllocatedUnfairLock<[FakeWebSocketRepository.Call]>(initialState: [])
    fixture.fakes.whistleSession.probe(at: .closed) {
      atClose.withLock { $0 = socket.calls }
    }
    try await fixture.fakes.signIn()
    initializer.start()
    try await fixture.waitFor("no connect") { fixture.socketCalls(.connect) >= 1 }

    // When the user logs out
    try await fixture.fakes.signOut()
    try await fixture.waitFor("no disconnect") { fixture.socketCalls(.disconnect) >= 1 }

    // Then the links ended first: no disconnect, no handler removed yet
    #expect(fixture.fakes.whistleSession.events == [.opened, .closed])
    let calls = atClose.withLock { $0 }
    #expect(!calls.contains(.disconnect))
    for id in InitializerFixture.handlerIds {
      #expect(!calls.contains(.removeMessageHandler(id: id)), "\(id) was removed before the end")
    }
  }
}
