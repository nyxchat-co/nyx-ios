import Foundation
import GRDB
import Navia
import NyxDomain
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import os

@testable import NyxPay

/// An encrypted database in a folder of the test's own, with the wallet over it.
final class PayTestDatabase: Sendable {
  let folder = TemporaryFolder()
  let database: NyxDatabase
  let store: PayStore

  init() throws {
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    database = try NyxDatabase.open(
      passphraseProvider: FakeDatabasePassphraseProvider(
        passphrase: (0..<32).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }),
      directory: folder.url.appending(path: "db", directoryHint: .isDirectory))
    store = PayStore(database: database)
  }

  deinit {
    try? database.close()
  }
}

/// Answers each `fund` frame with the next scripted reply and keeps what was sent.
final class ScriptedFundSender: PayFundSending {
  private let state = OSAllocatedUnfairLock(
    initialState: (replies: [PayFundClient.Reply](), sent: [[PayFundCodec.Item]]()))

  init(_ replies: [PayFundClient.Reply]) {
    state.withLock { $0.replies = replies }
  }

  var sent: [[PayFundCodec.Item]] { state.withLock { $0.sent } }

  func fund(_ items: [PayFundCodec.Item]) async throws -> PayFundClient.Reply {
    state.withLock { state in
      state.sent.append(items)
      return state.replies.isEmpty ? .unanswered : state.replies.removeFirst()
    }
  }
}

func payToken(_ byte: UInt8) -> Data { Data(repeating: byte, count: 8) }

func payKeysDocument(epochs: [String], issuerOnion: String = "issuer.onion") -> PayKeysDocument {
  PayKeysDocument(
    json: "{}",
    keys: PayKeys(
      version: 1, issuerOnion: issuerOnion, batch: 2, generatedAt: "2026-12-01T00:00:00Z",
      expiresAt: "2027-12-01T00:00:00Z",
      keys: epochs.map {
        PayKeyEntry(epoch: $0, spki: Data(), keyId: Data(), issuerOnion: issuerOnion)
      }),
    directoryKey: Data())
}

struct FixedKeys: PayKeysSource {
  let document: PayKeysDocument?

  func document(forEpoch epoch: String) async throws -> PayKeysDocument {
    guard let document else { throw PayKeysError.unavailable }
    return document
  }
}

struct FixedCredentials: EntitlementSource {
  let values: [PayCredential]

  init(_ values: PayCredential...) {
    self.values = values
  }

  init(values: [PayCredential]) {
    self.values = values
  }

  func credentials() async throws -> [PayCredential] { values }
}

/// Unblinds any response into the tokens `payToken(1)` and `payToken(2)`.
struct FakeBlinding: PayBlinding {
  var failsFinalize: (any Error)?
  let batch: Int
  private let blinded = OSAllocatedUnfairLock(initialState: 0)

  init(failsFinalize: (any Error)? = nil, batch: Int = 2) {
    self.failsFinalize = failsFinalize
    self.batch = batch
  }

  /// Every call blinds a new request, as the real blinding draws a new factor.
  func blind(document: PayKeysDocument, epoch: String, now: Int64) throws -> (
    request: Data, state: Data
  ) {
    let count = blinded.withLock { value in
      value += 1
      return value
    }
    return (Data("request-\(epoch)-\(count)".utf8), Data("state-\(epoch)-\(count)".utf8))
  }

  func finalize(state: Data, response: Data) throws -> [Data] {
    if let failsFinalize { throw failsFinalize }
    return (1...batch).map { payToken(UInt8($0)) }
  }
}

/// Answers each request with the next scripted response, and keeps the requests.
final class ScriptedRoute: PayRoute {
  enum Step: Sendable {
    case respond(Int, String)
    case fail
  }

  private struct Failure: Error {}

  private let state = OSAllocatedUnfairLock(
    initialState: (steps: [Step](), requests: [PayHttpRequest]()))

  /// What a question for the number of family slots gets; it is not among `requests`.
  private let slotCount: @Sendable (PayHttpRequest) -> Step

  init(_ steps: [Step], slotCount: @escaping @Sendable (PayHttpRequest) -> Step = { _ in .fail }) {
    self.slotCount = slotCount
    state.withLock { $0.steps = steps }
  }

  var requests: [PayHttpRequest] { state.withLock { $0.requests } }

  func send(_ request: PayHttpRequest) async throws -> PayHttpResponse {
    let step =
      request.endpoint == .familySlotCount
      ? slotCount(request)
      : state.withLock { state -> Step in
        state.requests.append(request)
        return state.steps.isEmpty ? .fail : state.steps.removeFirst()
      }
    switch step {
    case .respond(let status, let body):
      return PayHttpResponse(status: status, body: Data(body.utf8))
    case .fail: throw Failure()
    }
  }
}
