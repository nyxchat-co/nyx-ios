import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPushCore
import NyxTestSupport
import Testing
import os

@testable import NyxPush

/// The post of `docs/protocols/calls.md`, "Ring dismiss", against a server on the loopback
/// interface: what it sends, when it sends nothing, and that it asks once. The port of
/// nyx-android's `RingDismissClientTest`.
@Suite(.timeLimit(.minutes(1)))
struct RingDismissClientTests {
  private static let bytes: [UInt8] = (1...16).map { $0 }

  private let folder = TemporaryFolder()
  private let preferences = FlakyAutoDownloadPreferences()
  private let mirror = DirectMirror()
  private let store: PushStateStore

  init() throws {
    store = PushStateStore(baseDirectory: folder.url.appending(path: "group"))
    preferences.values = [MediatorRouteStore.keyPrivacyLevel: PrivacyLevel.standard.rawValue]
    try store.update { _ in PushState(token: "token", registeredDay: 20_366, currentKey: .a) }
  }

  private func client(
    _ origin: String, route: MediatorRouteStore? = nil,
    background: Recorded = Recorded()
  ) -> RingDismissClient {
    RingDismissClient(
      route: route ?? MediatorRouteStore(preferences: preferences, pushMirror: mirror),
      store: store, origin: { origin }, pinning: ServerTrustPinning(),
      requiresPinnedHost: false,
      inBackgroundTime: { work in
        background.add("begin")
        await work()
        background.add("end")
      })
  }

  private func server() async throws -> LoopbackHTTPServer {
    let server = try LoopbackHTTPServer()
    try await server.start()
    return server
  }

  @Test("posts the 22 characters of the token with nothing about the phone, and wipes it")
  func posts() async throws {
    let server = try await server()
    defer { server.stop() }
    server.enqueue(.init(204))
    let background = Recorded()
    let token = try #require(DismissToken(Self.bytes))

    await client(server.origin, background: background).dismiss(token)

    let request = try await server.takeRequest()
    #expect(request.method == "POST")
    #expect(request.path == "/ring/v1/dismiss")
    #expect(request.query == nil)
    let body = String(decoding: request.body, as: UTF8.self)
    #expect(body.count == 22)
    #expect(Base64Url.decode(body).map(Array.init) == Self.bytes)
    #expect(request.header("User-Agent") == "nyx")
    #expect(request.header("Accept-Language")?.isEmpty != false)
    #expect(request.header("Cookie") == nil)
    #expect(request.header("Authorization") == nil)
    #expect(token.isWiped)
    #expect(background.all == ["begin", "end"])
  }

  enum Without: CaseIterable {
    case unchosen, tor, maximum, raiseUnderWay, lockedWithoutMirror, noRegistration, signingOut,
      withdrawalOwed, unreadableState
  }

  @Test(
    "sends nothing unless the level is positively Standard and this install is registered",
    arguments: Without.allCases)
  func sendsNothing(without: Without) async throws {
    let server = try await server()
    defer { server.stop() }
    switch without {
    case .unchosen: preferences.values = [:]
    case .tor: preferences.values = [MediatorRouteStore.keyPrivacyLevel: PrivacyLevel.tor.rawValue]
    case .maximum:
      preferences.values = [MediatorRouteStore.keyPrivacyLevel: PrivacyLevel.maximum.rawValue]
    case .raiseUnderWay: break
    case .lockedWithoutMirror: preferences.unreadable(MediatorRouteStore.keyPrivacyLevel)
    case .noRegistration: try store.clear()
    case .signingOut: try store.update { _ in PushState.loggedOutCleanUpOwed }
    case .withdrawalOwed: try store.update { _ in PushState.unreadable }
    case .unreadableState:
      try Data("x".utf8).write(to: store.directory.appending(path: "state"))
    }
    let route = MediatorRouteStore(preferences: preferences, pushMirror: mirror)
    if without == .raiseUnderWay { route.setRaisePending(true) }
    let token = try #require(DismissToken(Self.bytes))

    await client(server.origin, route: route).dismiss(token)

    #expect(server.connectionCount == 0)
    #expect(token.isWiped)
  }

  @Test("sends on a locked phone when the last level this install read was Standard")
  func lockedPhone() async throws {
    let server = try await server()
    defer { server.stop() }
    server.enqueue(.init(204))
    _ = MediatorRouteStore(preferences: preferences, pushMirror: mirror)
    preferences.unreadable(MediatorRouteStore.keyPrivacyLevel)

    await client(server.origin).dismiss(try #require(DismissToken(Self.bytes)))

    #expect(server.requestCount == 1)
  }

  @Test("sends nothing to a host no pin names, or over plain HTTP, outside a test")
  func pinnedHostOnly() async throws {
    let server = try await server()
    defer { server.stop() }
    for origin in [server.origin, "https://127.0.0.1:\(server.portNumber)"] {
      let pinned = RingDismissClient(
        route: MediatorRouteStore(preferences: preferences, pushMirror: mirror), store: store,
        origin: { origin }, inBackgroundTime: { await $0() })
      await pinned.dismiss(try #require(DismissToken(Self.bytes)))
    }

    #expect(server.connectionCount == 0)
  }

  @Test(
    "makes one request whatever the answer",
    arguments: [307, 408, 429, 503])
  func oneRequest(status: Int) async throws {
    let server = try await server()
    defer { server.stop() }
    let headers: [(name: String, value: String)] =
      status == 307
      ? [("Location", "\(server.origin)/elsewhere")] : [("Retry-After", "0")]
    for _ in 0..<3 { server.enqueue(.init(status, headers: headers)) }

    await client(server.origin).dismiss(try #require(DismissToken(Self.bytes)))

    #expect(server.requestCount == 1)
  }

  @Test("a raise ends a post that still waits for its answer")
  func raiseCancels() async throws {
    let server = try await server()
    defer { server.stop() }
    var silent = LoopbackHTTPServer.Response(204)
    silent.withholdsHead = true
    server.enqueue(silent)
    let route = MediatorRouteStore(preferences: preferences, pushMirror: mirror)
    let sender = client(server.origin, route: route)
    let token = try #require(DismissToken(Self.bytes))
    let post = Task { await sender.dismiss(token) }
    _ = try await server.takeRequest()
    let begun = ContinuousClock.now

    route.setRaisePending(true)
    await post.value

    #expect(ContinuousClock.now - begun < .seconds(2))
    #expect(token.isWiped)
  }

  @Test("waits for no answer longer than four seconds")
  func givesUp() async throws {
    let server = try await server()
    defer { server.stop() }
    var silent = LoopbackHTTPServer.Response(204)
    silent.withholdsHead = true
    server.enqueue(silent)
    let begun = ContinuousClock.now

    await client(server.origin).dismiss(try #require(DismissToken(Self.bytes)))

    let waited = ContinuousClock.now - begun
    #expect(waited >= .seconds(3))
    #expect(waited < .seconds(8))
    #expect(server.requestCount == 1)
  }
}

/// The mirror of the route store, in memory.
private final class DirectMirror: PushAllowedMirror {
  private let flags = OSAllocatedUnfairLock(initialState: (push: Bool?.none, direct: false))
  func current() -> Bool? { flags.withLock { $0.push } }
  func save(_ allowed: Bool) { flags.withLock { $0.push = allowed } }
  func isDirect() -> Bool { flags.withLock { $0.direct } }
  func saveDirect(_ direct: Bool) { flags.withLock { $0.direct = direct } }
}

private final class Recorded: Sendable {
  private let lines = OSAllocatedUnfairLock(initialState: [String]())
  func add(_ line: String) { lines.withLock { $0.append(line) } }
  var all: [String] { lines.withLock { $0 } }
}
