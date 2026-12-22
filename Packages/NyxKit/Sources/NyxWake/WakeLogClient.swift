import Foundation
import NyxFoundation
import NyxOnion
import NyxTor

/// Where a pass reads the wake log. `TorWakeLogClient` reads it over Tor; a test hands in pages.
public protocol WakeLogReader: Sendable {
  /// The entries of `day` from `from` on, or nil when the day is outside the log's retention.
  ///
  /// - Throws: when the log could not be read.
  func page(day: UInt32, from: UInt64) async throws -> WakeLogPage?
}

/// The wake log could not be read: an answer that is no page, or a status the log does not give.
public struct WakeLogReadError: Error, Sendable, Equatable, CustomStringConvertible {
  public let reason: String
  public var description: String { "Wake log not read: \(reason)" }
}

/// The client of the mediator's public wake log (`docs/protocols/mailboxes.md`, "The wake log"),
/// over Tor on the isolation key `nyx-wake` to the baked onion address: `GET /wake/v1/log?day&from`,
/// and the WebSocket `/wake/v1/stream`, which sends the log from a cursor and then every new entry in
/// batches. It never authenticates and carries no session: every reader gets the same bytes. The
/// stream asks for a proof of work over the fixed text `wake` in place of a DID.
public struct TorWakeLogClient: WakeLogReader {
  private static let notFound = 404
  private static let subscribeType = "https://didcomm.org/navia/1.0/wake-subscribe"
  private static let maxBody =
    AppConstants.Mailbox.logHeaderBytes
    + AppConstants.Mailbox.logMaxEntries * AppConstants.Mailbox.tagBytes

  private let torHttp: TorHttp
  private let onionHosts: OnionHosts
  private let pow: any PowSolver

  public init(torHttp: TorHttp, onionHosts: OnionHosts, pow: any PowSolver) {
    self.torHttp = torHttp
    self.onionHosts = onionHosts
    self.pow = pow
  }

  public func page(day: UInt32, from: UInt64) async throws -> WakeLogPage? {
    guard !onionHosts.hosts.isEmpty else { throw WakeLogReadError(reason: "no onion host") }
    let session = try await torHttp.session(for: AppConstants.Mailbox.wakeIsolationKey)
    var failure: (any Error)?
    for host in onionHosts.hosts {
      guard var parts = URLComponents(string: "http://\(host)/wake/v1/log") else { continue }
      parts.queryItems = [
        URLQueryItem(name: "day", value: String(day)),
        URLQueryItem(name: "from", value: String(from)),
      ]
      guard let url = parts.url else { continue }
      do {
        let (data, response) = try await session.data(for: URLRequest(url: url))
        guard let http = response as? HTTPURLResponse else {
          throw WakeLogReadError(reason: "no HTTP answer")
        }
        if http.statusCode == Self.notFound { return nil }
        guard http.statusCode == 200, data.count <= Self.maxBody,
          let page = WakeLogPage(bytes: data)
        else { throw WakeLogReadError(reason: "status \(http.statusCode)") }
        return page
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        failure = error
      }
    }
    throw failure ?? WakeLogReadError(reason: "no host answered")
  }

  /// The pieces of the log from `day` and `from` on, then every new one, until the socket ends or
  /// the consumer stops; an end is the stream's finish, with the cause when the socket failed. One
  /// socket, to the host `attempt` picks: the caller redials with `attempt` counting the failures
  /// since the last good frame.
  public func stream(day: UInt32, from: UInt64, attempt: Int) -> AsyncThrowingStream<
    WakeLogPage, any Error
  > {
    let (stream, continuation) = AsyncThrowingStream.makeStream(of: WakeLogPage.self)
    let work = Task {
      do {
        try await run(day: day, from: from, attempt: attempt) { continuation.yield($0) }
        continuation.finish()
      } catch {
        continuation.finish(throwing: error)
      }
    }
    continuation.onTermination = { _ in work.cancel() }
    return stream
  }

  private func run(
    day: UInt32, from: UInt64, attempt: Int, deliver: @Sendable (WakeLogPage) -> Void
  ) async throws {
    let hosts = onionHosts.hosts
    guard !hosts.isEmpty,
      let url = URL(string: "ws://\(hosts[attempt % hosts.count])/wake/v1/stream")
    else { throw WakeLogReadError(reason: "no onion host") }
    let session = try await torHttp.session(for: AppConstants.Mailbox.wakeIsolationKey)
    let task = try session.webSocketTask(with: url)
    task.maximumMessageSize = Self.maxBody + 1
    task.resume()
    defer { task.cancel(with: .normalClosure, reason: nil) }

    guard case .string(let hello) = try await task.receive(),
      let offer = Self.hello(hello)
    else { throw WakeLogReadError(reason: "no hello") }
    let counter = try await pow.solve(
      nonce: offer.nonce, did: AppConstants.Mailbox.wakePowText, bits: offer.bits)
    let subscribe: [String: Any] = [
      "type": Self.subscribeType, "challenge": offer.challenge, "pow": ["n": counter],
      "day": day, "from": from,
    ]
    let body = try JSONSerialization.data(withJSONObject: subscribe)
    try await task.send(.string(String(decoding: body, as: UTF8.self)))
    while true {
      switch try await task.receive() {
      case .data(let bytes):
        guard let page = WakeLogPage(bytes: bytes) else {
          throw WakeLogReadError(reason: "a frame that is no page")
        }
        deliver(page)
      case .string: continue
      @unknown default: continue
      }
    }
  }

  private struct Offer {
    let challenge: String
    let nonce: Data
    let bits: Int
  }

  /// The hello of the stream, or nil when `text` is not one or asks for work this client does not
  /// give.
  private static func hello(_ text: String) -> Offer? {
    guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
      let type = object["type"] as? String, type.hasSuffix("/hello"),
      let challenge = object["challenge"] as? String, let nonce = Base64Url.decode(challenge),
      let pow = object["pow"] as? [String: Any], pow["alg"] as? String == "sha256",
      let bits = pow["bits_known"] as? Int, (0...AppConstants.Mailbox.wakePowMaxBits).contains(bits)
    else { return nil }
    return Offer(challenge: challenge, nonce: nonce, bits: bits)
  }
}
