import Foundation
import NyxData
import NyxFoundation
import NyxOnion
import NyxTor

/// What the report's route needs of Tor: the controller's start with a hold, its release and its
/// status.
protocol DiagTor: Sendable {
  func statusUpdates() -> AsyncStream<TorStatus>
  func start(choice: @Sendable () async throws -> TorBridgeChoice, hold: TorHold?) async throws
    -> TorStatus
  func release(_ hold: TorHold) async
}

extension TorController: DiagTor {}

/// The report's PUT, over Tor to the mediator's onion service and by no other way: a report that
/// Tor cannot carry stays on the phone. Each send is on an isolation key of its own, so its circuit
/// carries nothing else, the socket and the blobs included.
///
/// It asks `GET /diag/v1/challenge` for a nonce, solves `pow-v1` over `diag:<id>` and sends the
/// body with `Diag-Pow: <nonce>.<counter>`.
struct TorDiagTransport: DiagTransport {
  static let isolationPrefix = "nyx-diag-"
  static let readyWait: Duration = .seconds(150)
  static let powHeader = "Diag-Pow"
  static let maxChallengeBits = 28

  private let tor: any DiagTor
  private let torHttp: TorHttp
  private let onionHosts: OnionHosts
  private let bridges: @Sendable () async throws -> TorBridgeChoice
  private let pow: any PowSolver

  init(
    tor: any DiagTor, torHttp: TorHttp, onionHosts: OnionHosts,
    bridges: @escaping @Sendable () async throws -> TorBridgeChoice, pow: any PowSolver
  ) {
    self.tor = tor
    self.torHttp = torHttp
    self.onionHosts = onionHosts
    self.bridges = bridges
    self.pow = pow
  }

  func put(id: String, ciphertext: Data) async throws -> Int {
    guard let host = onionHosts.hosts.first else { throw DiagRouteError.noOnionHost }
    _ = try await tor.start(choice: bridges, hold: .diag)
    let key = Self.isolationPrefix + UUID().uuidString
    do {
      let status = try await carry(id: id, ciphertext: ciphertext, host: host, key: key)
      await finish(key)
      return status
    } catch {
      await finish(key)
      throw error
    }
  }

  private func carry(id: String, ciphertext: Data, host: String, key: String) async throws -> Int {
    guard await ready() else { throw DiagRouteError.torNotReady }
    let session = try await torHttp.session(for: key)
    let (body, response) = try await session.data(for: try Self.challengeRequest(host: host))
    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
      let challenge = Self.challenge(from: body)
    else { throw DiagRouteError.noChallenge }
    let counter = try await pow.solve(
      nonce: challenge.nonce, did: "diag:\(id)", bits: challenge.bits)
    let header = "\(challenge.text).\(counter)"
    let (_, answer) = try await session.data(
      for: try Self.putRequest(host: host, id: id, ciphertext: ciphertext, header: header))
    guard let answered = answer as? HTTPURLResponse else { throw DiagRouteError.noChallenge }
    return answered.statusCode
  }

  static func challengeRequest(host: String) throws -> URLRequest {
    guard let url = URL(string: "http://\(host)/diag/v1/challenge") else {
      throw DiagRouteError.noOnionHost
    }
    return URLRequest(url: url)
  }

  static func putRequest(host: String, id: String, ciphertext: Data, header: String) throws
    -> URLRequest
  {
    guard let url = URL(string: "http://\(host)/diag/v1/reports/\(id)") else {
      throw DiagRouteError.noOnionHost
    }
    var request = URLRequest(url: url)
    request.httpMethod = "PUT"
    request.httpBody = ciphertext
    request.setValue(header, forHTTPHeaderField: powHeader)
    request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
    return request
  }

  /// The nonce as the mediator wrote it, its 16 bytes and the bits it asks, or nil for an answer
  /// that is none of these or asks for more work than the mediator ever does.
  static func challenge(from body: Data) -> (text: String, nonce: Data, bits: Int)? {
    guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
      let text = object["nonce"] as? String, let nonce = Base64Url.decode(text, length: 16),
      let bits = object["bits"] as? Int, (0...maxChallengeBits).contains(bits)
    else { return nil }
    return (text, nonce, bits)
  }

  private func ready() async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        for await status in tor.statusUpdates() where status == .ready { return true }
        return false
      }
      group.addTask {
        try? await Task.sleep(for: Self.readyWait)
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      return first
    }
  }

  private func finish(_ key: String) async {
    torHttp.release(key)
    await tor.release(.diag)
  }
}

/// The report could not be carried: the reason only.
enum DiagRouteError: Error, Sendable, Equatable {
  case noOnionHost
  case torNotReady
  case noChallenge
}
