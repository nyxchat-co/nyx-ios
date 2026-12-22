import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxPersistence
import NyxProtocol

/// Where a new receive DID comes from. With the maximum anonymity mode off it is a pairwise DID of
/// the main account, as before. With it on the DID is a mailbox, and it is not handed back until the
/// mailbox exists end to end: recorded in the registry and the table, its own link authenticated
/// over Tor, its wake key registered with the mediator (`push-register`, platform `wakelog`, no
/// token) and kept for the closed app, and its mark funded on its own socket when the wallet has a
/// token. A failure on the way closes what was made and is an error: the contact is never given a
/// DID of the main account instead.
///
/// No log line names a DID.
public final class ReceiveDidFactoryImpl: ReceiveDidFactory {
  private let anonymity: any MaximumAnonymityRepository
  private let naviaRepository: any NaviaRepository
  private let naviaManager: any MailboxDidMinting
  private let store: MailboxStore
  private let channel: any MailboxChannel
  private let wakeKeys: any WakeKeyRegistry
  private let funding: any MailboxFunding
  private let randomBytes: @Sendable (Int) -> [UInt8]
  private let log: NyxLog

  public convenience init(
    anonymity: any MaximumAnonymityRepository, naviaRepository: any NaviaRepository,
    naviaManager: any MailboxDidMinting, store: MailboxStore, channel: any MailboxChannel,
    wakeKeys: any WakeKeyRegistry, funding: any MailboxFunding
  ) {
    self.init(
      anonymity: anonymity, naviaRepository: naviaRepository, naviaManager: naviaManager,
      store: store, channel: channel, wakeKeys: wakeKeys, funding: funding,
      randomBytes: { count in (0..<count).map { _ in UInt8.random(in: 0...255) } },
      log: NyxLog(.chat))
  }

  init(
    anonymity: any MaximumAnonymityRepository, naviaRepository: any NaviaRepository,
    naviaManager: any MailboxDidMinting, store: MailboxStore, channel: any MailboxChannel,
    wakeKeys: any WakeKeyRegistry, funding: any MailboxFunding,
    randomBytes: @escaping @Sendable (Int) -> [UInt8], log: NyxLog
  ) {
    self.anonymity = anonymity
    self.naviaRepository = naviaRepository
    self.naviaManager = naviaManager
    self.store = store
    self.channel = channel
    self.wakeKeys = wakeKeys
    self.funding = funding
    self.randomBytes = randomBytes
    self.log = log
  }

  /// Where a new mailbox's restore count starts: a random number in `[0, 32768)`, so that no two
  /// mailboxes of one phone share a value the mediator could cluster them by.
  private func initialGen() -> Int {
    let bytes = randomBytes(2)
    return (Int(bytes[0]) << 8 | Int(bytes[1])) & 0x7FFF
  }

  public func mint(serviceEndpoint: String, routingKeys: [String]) async -> AppResult<String> {
    guard anonymity.isOn else {
      return await naviaRepository.generateDID(
        serviceEndpoint: serviceEndpoint, routingKeys: routingKeys)
    }
    var minted: String?
    do {
      let did = try await naviaManager.generateMailboxDid(
        uri: serviceEndpoint, routingKeys: routingKeys)
      minted = did
      let wakeKey = Data(randomBytes(WakeKeyLength.bytes))
      try await store.insert(MailboxRecord(did: did, wakeKey: wakeKey, gen: initialGen()))

      guard await channel.bringUp(did, timeout: AppConstants.Mailbox.bringUpTimeout) else {
        throw MailboxUnavailableError()
      }
      try await registerWakeLog(did: did, wakeKey: wakeKey)
      try wakeKeys.register(wakeKey: wakeKey)
      await funding.fundNew(mailboxDid: did)
      log.debug("A mailbox is ready")
      return .success(did)
    } catch is CancellationError {
      await abandon(minted)
      return .error(
        .generalError(message: "Mailbox creation was cancelled", cause: CancellationError()))
    } catch {
      log.error("A mailbox could not be made: \(errorTypeName(error))")
      await abandon(minted)
      return .error(.generalError(message: "A private mailbox could not be made"))
    }
  }

  private func registerWakeLog(did: String, wakeKey: Data) async throws {
    var members = JSONObject()
    members.put("platform", "wakelog")
    members.put("push_key", Base64Url.encode(wakeKey))
    members.put("wakes", JSONArray(["message"]))
    let reply = try await channel.request(
      whistleDid: did, type: MediatorPlaintext.typePushRegister, requires: [.push],
      members: members,
      timeout: AppConstants.Whistle.closeWaitForLink)
    guard reply.result == .acked else { throw MailboxUnavailableError() }
  }

  private func abandon(_ did: String?) async {
    guard let did else { return }
    // A tombstone, not a delete: the DID stays known as a mailbox, so nothing names it on main
    _ = try? await store.close(did: did)
    await channel.abandon(did)
  }

  private enum WakeKeyLength {
    static let bytes = 32
  }
}

/// What the factory needs of Navia: a new mailbox DID, recorded as a mailbox account.
public protocol MailboxDidMinting: Sendable {
  func generateMailboxDid(uri: String, routingKeys: [String]) async throws -> String
}

extension NaviaManager: MailboxDidMinting {}

/// The link of a new mailbox did not come up, or the mediator refused its wake registration.
public struct MailboxUnavailableError: Error {}
