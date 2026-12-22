import Foundation
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxFoundation
@testable import NyxPersistence

/// A new receive DID: a pairwise DID with the maximum anonymity mode off, a whole mailbox with it
/// on, and never a main-account DID in its place.
@Suite(.timeLimit(.minutes(1)))
struct ReceiveDidFactoryImplTests {
  let storage: TestDatabase
  let navia = FakeNaviaRepository()
  let channel = RecordingMailboxChannel()
  let minter = ScriptedMailboxMinter()
  let wakeKeys = WakeKeys()
  let funding = Funding()

  init() throws {
    storage = try TestDatabase()
  }

  private var store: MailboxStore { MailboxStore(database: storage.database) }

  private func factory(on: Bool) -> ReceiveDidFactoryImpl {
    ReceiveDidFactoryImpl(
      anonymity: Mode(isOn: on), naviaRepository: navia, naviaManager: minter, store: store,
      channel: channel, wakeKeys: wakeKeys, funding: funding,
      randomBytes: { count in [UInt8](repeating: 7, count: count) }, log: NyxLog(.chat))
  }

  private func mint(on: Bool = true) async -> AppResult<String> {
    await factory(on: on).mint(serviceEndpoint: "https://mediator.example", routingKeys: ["m"])
  }

  @Test("with the mode off the DID is a pairwise one and no mailbox exists")
  func modeOffIsPairwise() async throws {
    navia.stub { $0.generateDID = { _, _ in .success("did:peer:2.EzPairwise") } }

    let result = await mint(on: false)

    guard case .success(let did) = result else {
      Issue.record("no DID")
      return
    }
    #expect(did == "did:peer:2.EzPairwise")
    #expect(minter.minted.isEmpty)
    #expect(try await store.all().isEmpty)
  }

  @Test("with the mode on a mailbox is recorded, connected, registered for wake and funded")
  func modeOnMakesAWholeMailbox() async throws {
    let result = await mint()

    guard case .success(let did) = result else {
      Issue.record("no DID")
      return
    }
    #expect(minter.minted == [did])
    let row = try #require(try await store.get(did: did))
    #expect(row.state == .pending)
    #expect(channel.requests.map(\.type) == [MediatorPlaintext.typePushRegister])
    #expect(channel.requests.first?.whistleDid == did)
    #expect(wakeKeys.registered == [row.wakeKey])
    #expect(funding.funded == [did])
  }

  @Test("each new mailbox starts its gen at its own number in [0, 32768)")
  func newMailboxesGetDifferentGens() async throws {
    // Each draw is two bytes; the top bit of the first is set, so only the mask keeps it in range
    let draws = OSAllocatedUnfairLock(initialState: [[UInt8]]([[0xFF, 0xFF], [0x80, 0x01]]))
    let factory = ReceiveDidFactoryImpl(
      anonymity: Mode(isOn: true), naviaRepository: navia, naviaManager: minter, store: store,
      channel: channel, wakeKeys: wakeKeys, funding: funding,
      randomBytes: { count in
        count != 2
          ? [UInt8](repeating: 7, count: count) : draws.withLock { $0.removeFirst() }
      }, log: NyxLog(.chat))

    for _ in 0..<2 {
      _ = await factory.mint(serviceEndpoint: "https://mediator.example", routingKeys: ["m"])
    }

    let gens = try await store.all().map(\.gen).sorted()
    #expect(gens == [1, 32767])
  }

  @Test("a link that does not come up is an error and leaves no row")
  func linkDownIsAnErrorWithNoRow() async throws {
    channel.linkComes.withLock { $0 = false }

    let result = await mint()

    guard case .error = result else {
      Issue.record("a DID came back")
      return
    }
    #expect(try await store.all().allSatisfy { $0.state == .closed })
    #expect(try await store.dids().count == minter.minted.count)
    #expect(channel.abandoned == minter.minted)
    #expect(wakeKeys.registered.isEmpty)
    #expect(funding.funded.isEmpty)
  }

  @Test("a refused wake registration is an error, the row is dropped and the link is given up")
  func refusedWakeRegistrationIsRolledBack() async throws {
    channel.reply.withLock { $0 = .nacked(code: .rateLimited, retryAfterSeconds: nil) }

    let result = await mint()

    guard case .error = result else {
      Issue.record("a DID came back")
      return
    }
    #expect(try await store.all().allSatisfy { $0.state == .closed })
    #expect(try await store.dids().count == minter.minted.count)
    #expect(channel.abandoned == minter.minted)
    #expect(wakeKeys.registered.isEmpty)
  }

  @Test("with the mode on a DID is never taken from the main account")
  func neverFallsBackToTheMainAccount() async {
    channel.linkComes.withLock { $0 = false }
    navia.stub { $0.generateDID = { _, _ in .success("did:peer:2.EzPairwise") } }

    let result = await mint()

    if case .success = result { Issue.record("a DID came back") }
    #expect(navia.calls.isEmpty)
  }
}

struct Mode: MaximumAnonymityRepository {
  let isOn: Bool
  func observe() -> AsyncStream<Bool> { AsyncStream { $0.yield(isOn) } }
}

final class ScriptedMailboxMinter: MailboxDidMinting {
  private let dids = OSAllocatedUnfairLock(initialState: [String]())
  var minted: [String] { dids.withLock { $0 } }

  func generateMailboxDid(uri: String, routingKeys: [String]) async throws -> String {
    dids.withLock { list in
      let did = "did:peer:2.EzMinted\(list.count + 1)"
      list.append(did)
      return did
    }
  }
}

final class WakeKeys: WakeKeyRegistry {
  private let keys = OSAllocatedUnfairLock(initialState: [Data]())
  var registered: [Data] { keys.withLock { $0 } }
  func register(wakeKey: Data) throws { keys.withLock { $0.append(wakeKey) } }
}

final class Funding: MailboxFunding {
  private let dids = OSAllocatedUnfairLock(initialState: [String]())
  var funded: [String] { dids.withLock { $0 } }
  func fundNew(mailboxDid: String) async { dids.withLock { $0.append(mailboxDid) } }
}
