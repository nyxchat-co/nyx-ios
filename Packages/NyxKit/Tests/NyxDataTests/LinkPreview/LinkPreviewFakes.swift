import Darwin
import Foundation
import os

@testable import NyxData

// The fakes of the link preview tests: nothing here opens a socket outside the loopback server.

/// An address from its text, as `InetAddress.getByName` reads a literal.
func ipAddress(_ literal: String) -> IPAddress {
  var v4 = in_addr()
  if inet_pton(AF_INET, literal, &v4) == 1 {
    return IPAddress(bytes: withUnsafeBytes(of: &v4) { Array($0) })
  }
  var v6 = in6_addr()
  precondition(inet_pton(AF_INET6, literal, &v6) == 1, "not an address: \(literal)")
  return IPAddress(bytes: withUnsafeBytes(of: &v6) { Array($0) })
}

/// A resolver that answers with fixed addresses and counts, by host, how often it was asked.
final class FakeHostResolver: HostResolver, Sendable {
  private struct State {
    var answers: [String: [IPAddress]] = [:]
    var fallback: [IPAddress]
    var asked: [String] = []
  }

  private let state: OSAllocatedUnfairLock<State>

  init(_ fallback: [IPAddress]) {
    state = OSAllocatedUnfairLock(initialState: State(fallback: fallback))
  }

  func answer(_ host: String, with addresses: [IPAddress]) {
    state.withLock { $0.answers[host] = addresses }
  }

  /// The hosts asked for, in order.
  var asked: [String] { state.withLock { $0.asked } }

  func resolve(_ host: String) async throws -> [IPAddress] {
    state.withLock { state in
      state.asked.append(host)
      return state.answers[host] ?? state.fallback
    }
  }
}

/// A body that hands out `bytes` in pieces and records that it was closed.
final class FakeLinkBody: LinkBody, Sendable {
  private struct State {
    var rest: [UInt8]
    var closed = false
  }

  private let state: OSAllocatedUnfairLock<State>

  init(_ bytes: [UInt8]) {
    state = OSAllocatedUnfairLock(initialState: State(rest: bytes))
  }

  var isClosed: Bool { state.withLock { $0.closed } }

  func read(upTo count: Int) async throws -> [UInt8] {
    state.withLock { state in
      let piece = Array(state.rest.prefix(count))
      state.rest.removeFirst(piece.count)
      return piece
    }
  }

  func close() async {
    state.withLock { $0.closed = true }
  }
}

/// A transport that answers each request from `answer` and records what it was asked: the request
/// and the addresses it was allowed to dial.
final class FakeLinkTransport: LinkTransport, Sendable {
  struct Call: Sendable {
    let request: LinkRequest
    let addresses: [IPAddress]
  }

  private let calls = OSAllocatedUnfairLock(initialState: [Call]())
  private let answer: @Sendable (LinkRequest) throws -> LinkResponse

  init(_ answer: @escaping @Sendable (LinkRequest) throws -> LinkResponse) {
    self.answer = answer
  }

  var recorded: [Call] { calls.withLock { $0 } }

  func get(_ request: LinkRequest, via addresses: [IPAddress]) async throws -> LinkResponse {
    calls.withLock { $0.append(Call(request: request, addresses: addresses)) }
    return try answer(request)
  }
}

extension LinkResponse {
  static func page(_ html: String, status: Int = 200, type: String = "text/html; charset=utf-8")
    -> LinkResponse
  {
    LinkResponse(
      head: LinkResponseHead(
        status: status, headers: [.init(name: "Content-Type", value: type)]),
      body: FakeLinkBody(Array(html.utf8)))
  }

  static func redirect(to location: String) -> LinkResponse {
    LinkResponse(
      head: LinkResponseHead(status: 302, headers: [.init(name: "Location", value: location)]),
      body: FakeLinkBody([]))
  }
}
