import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxOnion
import NyxProtocol
import NyxTor

/// What a request of the issue flow asks for. Each route knows where that lives: the mediator's
/// onion service proxies `/pay/v1/issue` to the issuer, the clearnet issuer is its own host.
enum PayEndpoint: Sendable, Equatable {
  /// The batch request, `POST`.
  case issue
  /// The mediator's signed keys document, `GET`.
  case keys
  /// The replacement of a family plan's slots, `POST`.
  case familySlots
  /// The number of a family plan's slots that still work and of those not named, `POST`.
  case familySlotCount
}

/// One request of the issue flow, for a route to carry.
struct PayHttpRequest: Sendable, Equatable {
  let endpoint: PayEndpoint
  let body: Data?

  var method: String {
    switch endpoint {
    case .issue, .familySlots, .familySlotCount: "POST"
    case .keys: "GET"
    }
  }
}

struct PayHttpResponse: Sendable {
  let status: Int
  let body: Data
}

/// One way to the issuer: the mediator's onion service over Tor, or the clearnet endpoint.
protocol PayRoute: Sendable {
  func send(_ request: PayHttpRequest) async throws -> PayHttpResponse
}

/// The ways to the issuer and the mediator's keys document, tried in order: Tor with the person's
/// bridge choice, then the plain network. An answer of the issuer ends the walk,
/// whatever it says; a route that cannot carry the request, or whose answer is not the issuer's
/// (a proxy's error page), hands it to the next.
///
/// Which route answered is not logged.
struct PayIssueTransport: Sendable {
  private let routes: @Sendable () -> [any PayRoute]
  private let log: NyxLog

  /// `routes` is asked at every request, since the person's bridge choice can change between two.
  init(routes: @escaping @Sendable () -> [any PayRoute], log: NyxLog = NyxLog(.pay)) {
    self.routes = routes
    self.log = log
  }

  /// The issuer's answer to `request`, `.unavailable` when no route carried it to the issuer.
  func issue(_ request: PayHttpRequest) async throws -> PayIssueReply {
    for route in routes() {
      do {
        let response = try await route.send(request)
        let reply = PayIssueReply(status: response.status, body: response.body)
        if reply != .unavailable { return reply }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.debug("A route to the issuer failed (\(errorTypeName(error)))")
      }
    }
    return .unavailable
  }

  /// The issuer's answer to the replacement of a family plan's slots. A route that cannot carry
  /// the request, or whose answer is not one of the three the issuer gives, hands it to the next.
  func familySlots(_ body: Data) async throws -> SlotsReply {
    let request = PayHttpRequest(endpoint: .familySlots, body: body)
    for route in routes() {
      do {
        let response = try await route.send(request)
        if let reply = SlotsReply(status: response.status, body: response.body) { return reply }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.debug("A route to the issuer failed (\(errorTypeName(error)))")
      }
    }
    return .unreachable
  }

  /// How many working slots of a family plan are not among those `body` names, or nil when the
  /// issuer did not say. The first answer ends the walk, a mediator's that does not know the path included: the plain network is
  /// for a Tor that cannot be reached.
  func otherFamilySlots(_ body: Data) async throws -> Int? {
    let request = PayHttpRequest(endpoint: .familySlotCount, body: body)
    for route in routes() {
      do {
        let response = try await route.send(request)
        guard response.status == 200 else { return nil }
        return try? JSONDecoder().decode(SlotCount.self, from: response.body).others
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.debug("A route to the issuer failed (\(errorTypeName(error)))")
      }
    }
    return nil
  }

  private struct SlotCount: Decodable {
    let others: Int
  }

  /// The keys document, or nil when no route carried the request or it was not answered with 200.
  ///
  /// The document is public and the same for everybody, and a purchase waits for it, so the next
  /// route starts when the one before has not answered after `head` and the first answer wins. A
  /// batch request never does this: it keeps to the order.
  func keys(head: Duration = .seconds(20)) async throws -> Data? {
    let request = PayHttpRequest(endpoint: .keys, body: nil)
    return try await withThrowingTaskGroup(of: Data?.self) { group in
      for (place, route) in routes().enumerated() {
        group.addTask { [log] in
          try await Task.sleep(for: head * place)
          do {
            let response = try await route.send(request)
            return response.status == 200 ? response.body : nil
          } catch is CancellationError {
            throw CancellationError()
          } catch {
            log.debug("A route to the issuer failed (\(errorTypeName(error)))")
            return nil
          }
        }
      }
      for try await document in group {
        guard let document else { continue }
        group.cancelAll()
        return document
      }
      return nil
    }
  }
}

/// The issuer's answer to `POST /v1/family/slots`.
enum SlotsReply: Sendable, Equatable {
  case ok
  case notEntitled
  case rejected
  /// No route carried the request to the issuer, or its answer was not the issuer's.
  case unreachable

  /// The reply of an HTTP `status` and `body`; nil for one the issuer does not give. Anything but a
  /// 200 is read by the body's `error`, as a proxy's page can carry the same status.
  init?(status: Int, body: Data) {
    if status == 200 {
      self = .ok
      return
    }
    let fields = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    switch fields?["error"] as? String {
    case "not_entitled": self = .notEntitled
    case "bad_request": self = .rejected
    default: return nil
    }
  }
}

/// What the pay route needs of Tor: the controller's start with a hold, its release and its status.
protocol PayTor: Sendable {
  var status: TorStatus { get }
  func statusUpdates() -> AsyncStream<TorStatus>
  func start(choice: @Sendable () async throws -> TorBridgeChoice, hold: TorHold?) async throws
    -> TorStatus
  func release(_ hold: TorHold) async
}

extension TorController: PayTor {}

/// Remembers that Tor did not come up for a payment request, so that somebody on a network that
/// blocks Tor, who opens the app for less than the full wait, still gets a token. Nothing is
/// remembered or used while `gate` is closed (all chats go through Tor): there is no other route to
/// hurry to.
struct TorFailureMemory: Sendable {
  static let key = "pay_tor_failed_at"
  static let keepMillis: Int64 = 24 * 60 * 60 * 1000

  let preferences: any AutoDownloadPreferences
  let gate: ClearnetGate
  let nowMillis: @Sendable () -> Int64

  /// Whether Tor failed in the last day. The mark is not renewed by a later failure, so Tor gets
  /// its full wait again after that.
  var isFresh: Bool {
    guard let stored = try? preferences.getString(Self.key), let at = Int64(stored) else {
      return false
    }
    return (0..<Self.keepMillis).contains(nowMillis() - at)
  }

  func failed() { try? preferences.putString(Self.key, String(nowMillis())) }

  func cameUp() {
    guard let stored = try? preferences.getString(Self.key), !stored.isEmpty else { return }
    try? preferences.putString(Self.key, "")
  }
}

/// The mediator's onion service over Tor, on an isolation key of its own that no whistle, the
/// directory or the main account shares, so the circuit never carries anything else. The mediator
/// proxies `/pay/v1/issue` to the issuer inside its own network.
///
/// It starts Tor with the person's bridge choice, as every other holder does, and the controller
/// picks the route: a client that runs for that choice is used as it is, and the release at the end
/// stops Tor only when `TorHold.pay` was the last holder. The request goes to the next route when
/// the client does not become ready in time.
///
/// A Tor that is not ready after `firstWait` is noted in `memory` at once, not after the full wait,
/// which a short session never sees the end of. With a fresh note the request goes on to the plain
/// network there and then.
struct TorPayRoute: PayRoute {
  static let isolationKey = "nyx-pay"

  private let tor: any PayTor
  private let torHttp: TorHttp
  private let choice: @Sendable () throws -> TorBridgeChoice
  private let onionHost: String
  private let memory: TorFailureMemory?
  private let firstWait: Duration
  private let readyWait: Duration

  /// - Parameter memory: nil when the build names no plain address of the issuer to go on to.
  init(
    tor: any PayTor, torHttp: TorHttp, choice: @escaping @Sendable () throws -> TorBridgeChoice,
    onionHost: String, memory: TorFailureMemory?, firstWait: Duration = .seconds(30),
    readyWait: Duration = .seconds(150)
  ) {
    self.tor = tor
    self.torHttp = torHttp
    self.choice = choice
    self.onionHost = onionHost
    self.memory = memory
    self.firstWait = firstWait
    self.readyWait = readyWait
  }

  func send(_ request: PayHttpRequest) async throws -> PayHttpResponse {
    _ = try await tor.start(choice: choice, hold: .pay)
    do {
      let response = try await carry(request)
      await finish()
      return response
    } catch {
      await finish()
      throw error
    }
  }

  static func path(of endpoint: PayEndpoint) -> String {
    switch endpoint {
    case .issue: "/pay/v1/issue"
    case .keys: "/pay/keys"
    case .familySlots: "/pay/v1/family/slots"
    case .familySlotCount: "/pay/v1/family/slots/count"
    }
  }

  private func carry(_ request: PayHttpRequest) async throws -> PayHttpResponse {
    guard try await ready(request) else { throw PayRouteError.torNotReady }
    guard let url = URL(string: "http://\(onionHost)\(Self.path(of: request.endpoint))") else {
      throw PayRouteError.badRequest
    }
    let session = try await torHttp.session(for: Self.isolationKey)
    let (data, response) = try await session.data(for: Self.urlRequest(request, url: url))
    guard let http = response as? HTTPURLResponse else { throw PayRouteError.badResponse }
    return PayHttpResponse(status: http.statusCode, body: data)
  }

  private func ready(_ request: PayHttpRequest) async throws -> Bool {
    if await !isReady(within: firstWait) {
      try Task.checkCancellation()
      // The keys document is raced over both routes and its Tor request is cancelled early, which
      // says nothing about Tor
      if request.endpoint != .keys, let memory, !memory.gate.isClosed {
        if memory.isFresh { return false }
        memory.failed()
      }
      guard await isReady(within: readyWait - firstWait) else { return false }
    }
    memory?.cameUp()
    return true
  }

  private func isReady(within wait: Duration) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        for await status in tor.statusUpdates() where status == .ready { return true }
        return false
      }
      group.addTask {
        try? await Task.sleep(for: wait)
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      return first
    }
  }

  private func finish() async {
    torHttp.release(Self.isolationKey)
    await tor.release(.pay)
  }

  static func urlRequest(_ request: PayHttpRequest, url: URL) -> URLRequest {
    var urlRequest = URLRequest(url: url)
    urlRequest.httpMethod = request.method
    urlRequest.httpBody = request.body
    if request.body != nil {
      urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    return urlRequest
  }
}

/// The issuer's clearnet endpoint, on the app's pinned session, only while "Use Tor for all chats"
/// is off: that setting says nothing leaves for a clearnet host (`ClearnetGate`). The issuer is
/// its own host; the keys document is the mediator's.
struct ClearnetPayRoute: PayRoute {
  private let session: URLSession
  private let gate: ClearnetGate
  private let mediatorOrigin: String?
  private let issuerOrigin: String?

  init(
    session: URLSession, gate: ClearnetGate, mediator: MediatorOriginConfig, issuerOrigin: String?
  ) {
    self.session = session
    self.gate = gate
    mediatorOrigin = mediator.origin
    self.issuerOrigin = issuerOrigin
  }

  static func url(of endpoint: PayEndpoint, mediatorOrigin: String?, issuerOrigin: String?)
    -> URL?
  {
    let target =
      switch endpoint {
      case .issue: issuerOrigin.map { $0 + "/v1/issue" }
      case .keys: mediatorOrigin.map { $0 + "/pay/keys" }
      case .familySlots: issuerOrigin.map { $0 + "/v1/family/slots" }
      case .familySlotCount: issuerOrigin.map { $0 + "/v1/family/slots/count" }
      }
    return target.flatMap { URL(string: $0) }
  }

  func send(_ request: PayHttpRequest) async throws -> PayHttpResponse {
    try gate.check()
    guard
      let url = Self.url(
        of: request.endpoint, mediatorOrigin: mediatorOrigin, issuerOrigin: issuerOrigin)
    else { throw PayRouteError.badRequest }
    let (data, response) = try await session.data(
      for: TorPayRoute.urlRequest(request, url: url))
    guard let http = response as? HTTPURLResponse else { throw PayRouteError.badResponse }
    return PayHttpResponse(status: http.statusCode, body: data)
  }
}

/// A route could not carry a request. The message is the reason only.
enum PayRouteError: Error, Sendable, Equatable {
  case torNotReady
  case badRequest
  case badResponse
}
