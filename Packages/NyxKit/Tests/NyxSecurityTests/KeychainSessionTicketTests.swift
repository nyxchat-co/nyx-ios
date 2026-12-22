import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Security
import Testing

@testable import NyxSecurity

/// `KeychainSessionTicket`: the data keys sealed under a key held only in memory, in an item of the
/// app's private group, readable while the device is unlocked, given up at the first redeem. The
/// Keychain is `RecordingItemCalls` (`KeychainStoreTests`), as the test process has none.
@Suite(.timeLimit(.minutes(1)))
struct KeychainSessionTicketTests {
  private static let group = "ABCDE12345.com.nyx.nyxchat"

  private let calls = RecordingItemCalls()
  private let sink = RecordingLogSink()

  private func ticket(presence: (any PresenceLooking)? = nil) -> KeychainSessionTicket {
    KeychainSessionTicket(
      accessGroup: Self.group, items: calls, presence: presence, log: sink.log(.keys))
  }

  private var stored: Data? {
    try? KeychainStore(
      service: KeychainSessionTicket.service, accessGroup: Self.group, items: calls
    ).read(account: KeychainSessionTicket.account)
  }

  private static func bytes(_ keys: UnwrappedKeys) -> [UInt8] {
    let block = keys.toBlock()
    defer { block.wipe() }
    return block.withUnsafeBytes { Array($0) }
  }

  @Test("redeems the keys it sealed, once, and leaves no item and no key behind")
  func roundTrip() async throws {
    let ticket = ticket()
    let keys = UnwrappedKeys.testKeys(dbPassphrase: 0x11, naviaSeed: [0x22])

    try ticket.issue(keys)
    #expect(ticket.isHeld)
    #expect(stored?.count == KeychainSessionTicket.itemBytes)
    #expect(stored?.range(of: Data(Self.bytes(keys).prefix(8))) == nil, "the keys in the clear")

    let redeemed = try #require(try await ticket.redeem())
    #expect(Self.bytes(redeemed) == Self.bytes(keys))
    #expect(!ticket.isHeld)
    #expect(stored == nil)

    #expect(try await ticket.redeem() == nil)
  }

  @Test("another process finds the item and no key: nothing, and the item goes")
  func newProcessRedeemsNothing() async throws {
    try ticket().issue(.testKeys())

    let later = ticket()

    #expect(try await later.redeem() == nil)
    #expect(stored == nil)
  }

  @Test("a refused add throws and holds nothing")
  func refusedAdd() throws {
    let ticket = ticket()
    calls.refuseAll(with: errSecInteractionNotAllowed)

    #expect(throws: KeychainError(status: errSecInteractionNotAllowed)) {
      try ticket.issue(.testKeys())
    }
    #expect(!ticket.isHeld)
  }

  @Test("a refused read throws and gives the ticket up")
  func refusedRead() async throws {
    let ticket = ticket()
    try ticket.issue(.testKeys())
    calls.refuseAll(with: errSecInteractionNotAllowed)

    await #expect(throws: KeychainError(status: errSecInteractionNotAllowed)) {
      try await ticket.redeem()
    }
    #expect(!ticket.isHeld)
  }

  @Test(
    "an item that is not the one sealed redeems nothing and goes",
    arguments: [
      ("nonce", 0), ("sealed keys", 12), ("tag", KeychainSessionTicket.itemBytes - 1),
      ("truncated", -1),
    ])
  func tampered(_ part: String, _ offset: Int) async throws {
    let ticket = ticket()
    try ticket.issue(.testKeys())
    var item = [UInt8](try #require(stored))
    if offset < 0 { item.removeLast() } else { item[offset] ^= 0x01 }
    try KeychainStore(
      service: KeychainSessionTicket.service, accessGroup: Self.group, items: calls
    ).write(Data(item), account: KeychainSessionTicket.account)

    #expect(try await ticket.redeem() == nil, "\(part)")
    #expect(stored == nil)
  }

  @Test("a redeem the presence check refuses gives no keys")
  func presenceRefuses() async throws {
    let ticket = ticket(presence: Presence(refuses: true))
    try ticket.issue(.testKeys())

    #expect(try await ticket.redeem() == nil)
    #expect(stored == nil)
  }

  private struct Presence: PresenceLooking {
    let refuses: Bool
    func refusesResume() async -> Bool { refuses }
  }

  @Test("a new issue replaces the ticket before it, whose key no longer opens anything")
  func issueReplaces() async throws {
    let ticket = ticket()
    try ticket.issue(.testKeys(dbPassphrase: 0x01))
    try ticket.issue(.testKeys(dbPassphrase: 0x02))

    let redeemed = try #require(try await ticket.redeem())
    #expect(Self.bytes(redeemed) == Self.bytes(.testKeys(dbPassphrase: 0x02)))
  }

  @Test("discard gives the ticket up, and asks the Keychain no more once nothing is left")
  func discard() async throws {
    let ticket = ticket()
    try ticket.issue(.testKeys())

    ticket.discard()
    #expect(!ticket.isHeld)
    #expect(stored == nil)
    let deletes = calls.deletes.count

    ticket.discard()
    #expect(calls.deletes.count == deletes)
    #expect(try await ticket.redeem() == nil)
  }

  @Test("the first discard of a process removes an item a dead process left")
  func discardRemovesALeftover() throws {
    try ticket().issue(.testKeys())

    ticket().discard()

    #expect(stored == nil)
  }

  @Test(
    "stores a generic password of its own service in the app's group, unlocked, this device only, unsynced"
  )
  func attributes() throws {
    try ticket().issue(.testKeys())

    let attributes = try #require(calls.adds.last)
    #expect(attributes[kSecAttrService as String] as? String == "com.nyx.nyxchat.resume")
    #expect(attributes[kSecAttrAccessGroup as String] as? String == Self.group)
    #expect(attributes[kSecAttrSynchronizable as String] as? Bool == false)
    #expect(
      attributes[kSecAttrAccessible as String] as? String
        == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
  }
}
