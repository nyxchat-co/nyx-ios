import Foundation
import NyxFoundation
import NyxNetwork
import NyxProtocol
import NyxTor

/// What `POST /gcall/join` or `POST /gcall/peek` answered.
public struct GroupCallJoinReply: Sendable, Equatable {
  public let status: Int
  public let body: Data
  /// The `Retry-After` of a refusal, in seconds.
  public let retryAfter: Int?

  public init(status: Int, body: Data, retryAfter: Int? = nil) {
    self.status = status
    self.body = body
    self.retryAfter = retryAfter
  }

  init(status: Int, body: Data, response: HTTPURLResponse) {
    let retry = response.value(forHTTPHeaderField: "Retry-After")
      .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    self.init(
      status: status, body: body, retryAfter: retry.flatMap { $0 >= 0 ? min($0, 3_600) : nil })
  }
}

/// One way to the mediator's anonymous group call routes: the clearnet host, or the onion service
/// over Tor. The request carries no account, no DID and no session, so it is never sent on an
/// authenticated socket.
///
/// `isolation` names the circuit of the call's room on a route that has circuits: every request
/// about one room goes on it, and nothing else does.
public protocol GroupCallJoinRoute: Sendable {
  func post(_ body: Data, path: String, isolation: String) async throws -> GroupCallJoinReply
  /// Gives back what `isolation` holds.
  func release(_ isolation: String)
}

extension GroupCallJoinRoute {
  /// `POST /gcall/join`.
  public func post(_ body: Data, isolation: String) async throws -> GroupCallJoinReply {
    try await post(body, path: ClearnetGroupCallJoin.path, isolation: isolation)
  }
}

/// A route could not carry the request. The text is the reason only.
public enum GroupCallJoinRouteError: Error, Sendable, Equatable {
  case torNotReady
  case badRequest
  case badResponse
}

/// The mediator's clearnet origin, on the app's pinned session, and only while "Use Tor for all
/// chats" is off (`ClearnetGate`).
public struct ClearnetGroupCallJoin: GroupCallJoinRoute {
  static let path = "/gcall/join"
  static let peekPath = "/gcall/peek"

  private let session: URLSession
  private let gate: ClearnetGate
  private let origin: String?

  public init(session: URLSession, gate: ClearnetGate, origin: MediatorOriginConfig) {
    self.session = session
    self.gate = gate
    self.origin = origin.origin
  }

  public func post(_ body: Data, path: String, isolation: String) async throws
    -> GroupCallJoinReply
  {
    try gate.check()
    guard let origin, let url = URL(string: origin + path) else {
      throw GroupCallJoinRouteError.badRequest
    }
    let (data, response) = try await session.data(for: Self.request(body, url: url))
    guard let http = response as? HTTPURLResponse else { throw GroupCallJoinRouteError.badResponse }
    return GroupCallJoinReply(status: http.statusCode, body: data, response: http)
  }

  public func release(_ isolation: String) {}

  static func request(_ body: Data, url: URL) -> URLRequest {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.httpBody = body
    request.timeoutInterval = 15
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    return request
  }
}

/// The mediator's onion service, on the main account's Tor client: no clearnet host sees the
/// request, and the circuit is the room's own, shared with no blob call and no other room, so the
/// onion listener cannot tie a room to an account's transfers.
public struct OnionGroupCallJoin: GroupCallJoinRoute {
  private let route: MainOnionRoute
  private let wait: Duration

  public init(route: MainOnionRoute, wait: Duration = .seconds(60)) {
    self.route = route
    self.wait = wait
  }

  public func post(_ body: Data, path: String, isolation: String) async throws
    -> GroupCallJoinReply
  {
    guard await route.awaitReady(wait: wait) else { throw GroupCallJoinRouteError.torNotReady }
    var failure: any Error = GroupCallJoinRouteError.torNotReady
    for host in route.hosts {
      // A session made for a cancelled request would open the room's port again after its release
      try Task.checkCancellation()
      guard let url = URL(string: "http://\(host)\(path)") else { continue }
      do {
        let session = try await route.session(isolatedBy: isolation)
        let (data, response) = try await session.data(
          for: ClearnetGroupCallJoin.request(body, url: url))
        guard let http = response as? HTTPURLResponse else {
          throw GroupCallJoinRouteError.badResponse
        }
        return GroupCallJoinReply(status: http.statusCode, body: data, response: http)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        failure = error
      }
    }
    throw failure
  }

  public func release(_ isolation: String) {
    route.release(isolatedBy: isolation)
  }
}
