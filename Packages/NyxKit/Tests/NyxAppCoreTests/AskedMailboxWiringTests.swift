import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxAppCore
@testable import NyxData
@testable import NyxSecurity
@testable import NyxWake

/// A mailbox asked for on this device, as the real container follows it while a session is open.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct AskedMailboxWiringTests {
  @Test("a mailbox the person asked for is dialled for its first write while the session is open")
  func askedMailboxIsServed() async throws {
    let harness = try ContainerHarness()
    try harness.makeDatabase()
    let container = harness.container
    container.authenticationStateManager.setSetupCompletedState(true)
    // The database is the test host's one file: a DID of its own, and no mark of it left behind
    let did = "did:peer:2.EzAsked-\(UUID().uuidString)"
    let dialer = AskedDialer(owed: did)
    _ = container.singles.value("mailboxScheduler") { MailboxScheduler(dialer: dialer) }
    container.keyGate.load(.testKeys())
    try await container.authenticationStateManager.onLoginSuccess()
    let store = container.session().deviceStore
    container.mailboxMaintenance.onSessionOpen()

    try await store.noteSetupAsked(did, at: 1)
    try await store.holdFirstWrite(did, until: 0)
    let served = await waitUntil { dialer.swept.contains(did) }

    await container.mailboxMaintenance.onSessionClosed()
    try await store.forgetThisDevice(did)
    #expect(served)
  }
}

/// Holds no mailbox and no link, and records what is dialled as the sweep does.
private final class AskedDialer: MailboxDialer {
  private let owed: String
  private let dialled = OSAllocatedUnfairLock(initialState: [String]())

  var swept: [String] { dialled.withLock { $0 } }

  init(owed: String) {
    self.owed = owed
  }

  func mailboxes() async -> [MailboxActivity] { [] }
  func mailbox(of slot: String) async -> String? { nil }
  func dial(_ did: String) async -> Bool { true }
  func woken(_ dids: Set<String>) async {}
  func dialForSweep(_ did: String) async -> Bool {
    dialled.withLock { $0.append(did) }
    return true
  }
  func reportDue(openFor age: Duration) async -> String? { nil }
  func held() async -> Set<String> { [] }
  func awaitingFirstWrite() async -> Set<String> { [owed] }
  func hangUp(_ did: String) async {}
  func closeNextDue() async -> Bool { false }
  func isUp(_ did: String) async -> Bool { false }
}
