import Foundation
import NyxFixtures
import NyxFoundation
import NyxOnion
import Testing
import os

@testable import NyxTor
@testable import NyxWhistle

/// `TorWhistleSocketFactory`, the one place a whistle dials: a port of its own per whistle DID
/// (the DID is the isolation key), nothing dialled when Tor is not running or the build has no
/// onion host, and no other route to fall back on.
@Suite(.timeLimit(.minutes(1)))
struct TorWhistleSocketFactoryTests {
  static let didA = "did:peer:2.Ez6LSwhistleOne"
  static let didB = "did:peer:2.Ez6LSwhistleTwo"

  @Test("each whistle DID opens its own port, keyed by the DID, and release gives it back")
  func onePortPerWhistleDid() async throws {
    let ports = RecordingPorts()
    let factory = TorWhistleSocketFactory(
      torHttp: TorHttp(ports: ports, onionHosts: OnionFixtures.hosts),
      onionHosts: OnionFixtures.hosts)

    let first = try await factory.open(whistleDid: Self.didA, attempt: 0)
    let second = try await factory.open(whistleDid: Self.didB, attempt: 1)
    first.cancel()
    second.cancel()
    factory.release(whistleDid: Self.didA)

    #expect(ports.opened == [Self.didA, Self.didB])
    #expect(ports.closed == [Self.didA])
  }

  @Test("with Tor not running the dial throws and nothing else is tried")
  func noClearnetFallbackWithoutTor() async {
    let ports = RecordingPorts()
    ports.running = false
    let factory = TorWhistleSocketFactory(
      torHttp: TorHttp(ports: ports, onionHosts: OnionFixtures.hosts),
      onionHosts: OnionFixtures.hosts)

    await #expect(throws: TorNotRunningError.self) {
      _ = try await factory.open(whistleDid: Self.didA, attempt: 0)
    }
    #expect(ports.opened.isEmpty)
  }

  @Test("a build with no onion host dials nothing and opens no port")
  func noOnionHost() async {
    let ports = RecordingPorts()
    let factory = TorWhistleSocketFactory(
      torHttp: TorHttp(ports: ports, onionHosts: .none), onionHosts: .none)

    await #expect(throws: WhistleNoOnionHostError.self) {
      _ = try await factory.open(whistleDid: Self.didA, attempt: 0)
    }
    #expect(ports.opened.isEmpty)
  }
}

/// `TorPorts` that note the keys asked for; the SOCKS port is a closed loopback one, so a dial
/// that is made ends at once on this machine.
final class RecordingPorts: TorPorts, @unchecked Sendable {
  private let state = OSAllocatedUnfairLock(initialState: State())

  private struct State {
    var running = true
    var opened: [String] = []
    var closed: [String] = []
  }

  var running: Bool {
    get { state.withLock { $0.running } }
    set { state.withLock { $0.running = newValue } }
  }

  var opened: [String] { state.withLock { $0.opened } }
  var closed: [String] { state.withLock { $0.closed } }

  func openPort(isolationKey: String) async throws -> TorPort {
    try state.withLock { state in
      guard state.running else { throw TorNotRunningError() }
      state.opened.append(isolationKey)
    }
    return TorPort(number: 1, generation: 1, username: isolationKey)
  }

  func closePort(isolationKey: String) {
    state.withLock { $0.closed.append(isolationKey) }
  }

  func isCurrent(_ port: TorPort) -> Bool { running }

  func socksLogin(_ port: TorPort) throws -> TorSocksLogin {
    TorSocksLogin(username: port.username, password: "test")
  }
}
