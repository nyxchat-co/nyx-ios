import Foundation
import NyxDomain
import NyxPersistence
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// `LinkedCallRule`: from which DID of its own this device may take part in a call.
@Suite(.timeLimit(.minutes(1)))
struct LinkedCallRuleTests {
  /// `mailbox` nil is a DID that cannot be told.
  struct Case: Sendable {
    var linked = true
    var atMaximum = false
    var told: PrivacyLevel?
    var mailbox: Bool?
    let allowed: Bool
  }

  @Test(
    "at Maximum, its own or the main device's, a linked device calls only from a mailbox",
    arguments: [
      Case(linked: false, atMaximum: true, mailbox: false, allowed: true),
      Case(mailbox: false, allowed: true),
      Case(told: .tor, mailbox: false, allowed: true),
      Case(mailbox: nil, allowed: true),
      Case(atMaximum: true, mailbox: false, allowed: false),
      Case(told: .maximum, mailbox: false, allowed: false),
      Case(atMaximum: true, mailbox: true, allowed: true),
      Case(told: .maximum, mailbox: nil, allowed: false),
    ])
  func allows(line: Case) async throws {
    let storage = try TestDatabase()
    if line.linked {
      try await storage.deviceStore.putOwnDevice(
        OwnDeviceRecord(
          id: "main", name: "phone", platform: "android", main: true, linkOurDid: "ours",
          linkPeerDid: "peer"))
    }
    if let told = line.told {
      let index = try #require(PrivacyLevel.allCases.firstIndex(of: told))
      _ = try await storage.deviceStore.noteMainLevel(index, rev: 1, now: 1)
    }
    let rule = LinkedCallRule(
      directory: storage.devices, store: storage.deviceStore, isMaximum: { line.atMaximum },
      isMailbox: { _ in
        guard let mailbox = line.mailbox else { throw CancellationError() }
        return mailbox
      })

    #expect(await rule.allows("did:peer:2.EzWire") == line.allowed)
  }
}
