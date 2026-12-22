import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNavia

/// The tests of `NaviaManagerTests` on the message handed to pack; logging; helpers.
extension NaviaManagerTests {
  // MARK: The message handed to pack

  @Test("the message takes its id, type and body from a JSON object, and from and to from the call")
  func messageFromJSON() {
    let message = NaviaManager.outgoingMessage(
      #"{"id":"m-1","type":"t","body":"hi","from":"x","to":["y"]}"#,
      from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)

    #expect(
      message
        == OutgoingDIDCommMessage(
          id: "m-1", msgType: "t", body: "hi", from: NaviaFixture.ownDID,
          to: [NaviaFixture.peerDID]))
  }

  @Test("a member that is not text comes as org.json's text of it")
  func messageMembersAsText() {
    let message = NaviaManager.outgoingMessage(
      #"{"id":7,"type":null,"body":{"a":[1,true]}}"#, from: NaviaFixture.ownDID,
      to: NaviaFixture.peerDID)

    #expect(message.id == "7")
    #expect(message.msgType == "null")
    #expect(message.body == #"{"a":[1,true]}"#)
  }

  @Test(
    "a missing member falls back: a fresh id, the basic message type and the whole text as body")
  func messageFallbacks() {
    let text = #"{"other":1}"#

    let message = NaviaManager.outgoingMessage(
      text, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)

    expectFreshID(message.id)
    #expect(message.msgType == "https://example.org/protocols/basic/1.0/message")
    #expect(message.body == text)
  }

  @Test(
    "text that is not a JSON object becomes the body of a basic message with a fresh id",
    arguments: ["hello", "[1,2]", "\"quoted\"", "", "{broken"])
  func messageFromPlainText(text: String) {
    let message = NaviaManager.outgoingMessage(
      text, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)

    expectFreshID(message.id)
    #expect(message.msgType == "https://example.org/protocols/basic/1.0/message")
    #expect(message.body == text)
    #expect(message.from == NaviaFixture.ownDID)
    #expect(message.to == [NaviaFixture.peerDID])
  }

  @Test("every message without an id of its own gets a new one")
  func freshIDsDiffer() {
    let first = NaviaManager.outgoingMessage(
      "a", from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
    let second = NaviaManager.outgoingMessage(
      "a", from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)

    #expect(first.id != second.id)
  }

  /// `id` is the text of a random UUID as Java writes it: lowercase.
  func expectFreshID(_ id: String, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(UUID(uuidString: id) != nil, "\(id) is not a UUID", sourceLocation: sourceLocation)
    #expect(id == id.lowercased(), sourceLocation: sourceLocation)
    #expect(id.utf16.count == 36, sourceLocation: sourceLocation)
  }

  // MARK: Logging

  @Test("the logs name categories, counts and sizes, never DIDs, keys, values or messages")
  func logsCarryNoIdentifiers() async throws {
    let manager = try await initializedManager()
    _ = try await manager.generateDid(
      uri: NaviaFixture.serviceEndpoint, routingKeys: [NaviaFixture.routingKey])
    _ = try await manager.packRouted(
      NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
    _ = try await manager.packRoutedIfOpen(
      NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
    _ = try await manager.packDirect(
      NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.mediatorDID)
    _ = try await manager.packDirectIfOpen(
      NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.mediatorDID)
    _ = try await manager.unpackMessageIfOpen(NaviaFixture.packed)
    try await manager.insert(
      category: NaviaFixture.category, key: NaviaFixture.key, value: NaviaFixture.storedValue)
    _ = try await manager.get(category: NaviaFixture.category, key: NaviaFixture.key)
    _ = try await manager.getIfOpen(category: NaviaFixture.category, key: NaviaFixture.key)
    try await manager.insertBatch(
      category: NaviaFixture.category, items: [(NaviaFixture.key, NaviaFixture.storedValue)])
    _ = try await manager.getBatch(category: NaviaFixture.category, keys: [NaviaFixture.key])
    try await manager.removeDidKeysIfOpen(NaviaFixture.ownDID)
    await manager.close()

    // An open that fails with a message quoting a DID and a path
    let quoting = DidCommError.DatabaseError(
      message: "Database error: \(NaviaFixture.ownDID) at /secret/navia.db")
    navia.setBehaviour("open") { _ in throw quoting }
    _ = await failureOf { try await manager.initialize() }

    let secrets = [
      NaviaFixture.ownDID, NaviaFixture.peerDID, NaviaFixture.generatedDID,
      NaviaFixture.mediatorDID, NaviaFixture.serviceEndpoint, NaviaFixture.routingKey,
      NaviaFixture.key, NaviaFixture.storedValue, NaviaFixture.plaintext, NaviaFixture.packed,
      "/secret/navia.db", "did:",
    ]
    for line in logSink.messages {
      for secret in secrets {
        #expect(!line.contains(secret), "\(line) carries \(secret)")
      }
    }
    #expect(logSink.entries.allSatisfy { $0.category == NyxLog.Category.navia.name })
    #expect(logSink.messages(at: .error) == ["Failed to initialize Navia: DatabaseError"])
    #expect(logSink.messages.contains("Inserting data - category: contacts"))
    #expect(logSink.messages.contains("Routed message packed successfully, size: 22"))
    #expect(logSink.messages.contains("Direct message packed successfully, size: 22"))
    #expect(logSink.messages.contains("Batch get completed, found 1 items"))
  }

  @Test("an unexpected open failure is logged by its type alone")
  func unexpectedFailureLogsTheType() async {
    navia.setBehaviour("open") { _ in throw TestFailure("Keychain says did:peer:2.own") }

    _ = await failureOf { try await manager().initialize() }

    #expect(logSink.messages(at: .error) == ["Unexpected error initializing Navia: TestFailure"])
  }

  @Test("no log line of a failed initialize or close carries Navia's text or a throwable")
  func noLogLineOfAFailedInitializeOrClose() async throws {
    // Given an open that fails with a message naming a DID
    let did = "did:peer:2.Ez6LSnaviaFailure"
    navia.setBehaviour("open") { _ in
      throw DidCommError.DatabaseError(message: "Database error: no key for \(did)")
    }

    // When initialize fails and a later close runs
    _ = await failureOf { try await manager().initialize() }
    navia.setBehaviour("open", nil)
    try await initializedManager().close()

    // Then the failure is logged by its type, with no DID and no error folded into the line
    #expect(logSink.messages(at: .error) == ["Failed to initialize Navia: DatabaseError"])
    for line in logSink.messages {
      #expect(!line.contains("did:"), "\(line) carries a DID")
      #expect(!line.contains("Database error"), "\(line) carries Navia's text")
      #expect(!line.contains(" — "), "\(line) carries an error")
    }
  }

  // MARK: Helpers

  /// The work that blocks: building an instance, releasing an instance.
  static let blockingWork: Set = [
    FakeNavia.constructor, FakeNavia.release,
  ]

  /// Something reached Navia, nothing on the main thread, and the work that blocks on the
  /// manager's queue.
  func expectThreading(sourceLocation: SourceLocation = #_sourceLocation) {
    let calls = navia.calls
    #expect(!calls.isEmpty, "no call reached Navia", sourceLocation: sourceLocation)
    for call in calls {
      #expect(!call.onMain, "\(call.name) ran on the main thread", sourceLocation: sourceLocation)
      if Self.blockingWork.contains(call.name) {
        #expect(
          call.onQueue, "\(call.name) ran off the manager's queue", sourceLocation: sourceLocation)
      }
    }
  }

  func expectOnlyCall(
    _ method: String, args: [String], sourceLocation: SourceLocation = #_sourceLocation
  ) {
    #expect(navia.callNames == [method], sourceLocation: sourceLocation)
    #expect(navia.calls.first?.args == args, sourceLocation: sourceLocation)
    expectThreading(sourceLocation: sourceLocation)
  }
}
