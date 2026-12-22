import Foundation
import NyxFixtures
import NyxOnion
import NyxTestSupport
import Testing

@testable import NyxTor

/// `TorHttp`: no request of its sessions goes anywhere but into Tor's SOCKS port, the host name
/// travels to the proxy unresolved, and nothing outside the baked onion hosts is dialled. The
/// proxy is a real loopback SOCKS5 listener (`FakeSocksServer`) and the origin behind it a real
/// HTTP server. The port of nyx-android's `TorHttpTest`.
@Suite(.timeLimit(.minutes(2)))
final class TorHttpTests: @unchecked Sendable {
  private let host = OnionFixtures.live
  private let origin: LoopbackHTTPServer
  private var proxies: [FakeSocksServer] = []

  init() async throws {
    origin = try LoopbackHTTPServer()
    try await origin.start()
  }

  deinit {
    origin.stop()
    for proxy in proxies { proxy.close() }
  }

  private func socks(tunnelling: Bool = false) throws -> FakeSocksServer {
    let proxy = try FakeSocksServer(origin: tunnelling ? origin.portNumber : nil)
    proxies.append(proxy)
    return proxy
  }

  private func session(
    _ ports: FakePorts, hosts: OnionHosts = OnionFixtures.hosts, key: String = "directory"
  ) async throws -> TorSession {
    try await TorHttp(ports: ports, onionHosts: hosts).session(for: key)
  }

  private func get(_ session: TorSession, _ url: String) async throws -> (Data, URLResponse) {
    let target = try #require(URL(string: url))
    return try await session.data(for: URLRequest(url: target))
  }

  private func refusal(_ session: TorSession, _ url: String) async -> OnionDialRefusedError? {
    do {
      _ = try await get(session, url)
    } catch let error as OnionDialRefusedError {
      return error
    } catch {}
    return nil
  }

  // MARK: Only through the proxy, with the name unresolved

  @Test(
    "a request reaches the SOCKS port with the onion name as a name, port 80, and is never resolved"
  )
  func nameReachesProxy() async throws {
    let proxy = try socks()
    let session = try await session(FakePorts(port: proxy.port))

    // The directory transport retries on this mapping of a refused dial (SOCKS status 4)
    let failure = await #expect(throws: URLError.self) {
      try await get(session, "http://\(host)/orgs")
    }
    #expect(failure?.code == .badURL, "\(String(describing: failure))")

    let request = try #require(proxy.requests.first)
    #expect(proxy.requests.count == 1)
    #expect(request.addressType == 3, "the address type is not DOMAINNAME")
    #expect(request.host == host)
    #expect(request.port == 80)
  }

  @Test("the session's route is the SOCKS proxy on the IPv4 loopback literal, with no failover")
  func routeIsLoopbackSocks() async throws {
    let session = try await session(FakePorts(port: 4242))

    let proxies = session.urlSession.configuration.proxyConfigurations
    #expect(proxies.count == 1)
    let description = String(describing: proxies[0])
    #expect(proxies[0].allowFailover == false)
    #expect(description.contains("127.0.0.1"), "\(description)")
    #expect(description.contains("4242"), "\(description)")
  }

  @Test(
    "with the SOCKS port dead the request fails, and does not fall back to a lookup or a direct dial"
  )
  func deadPort() async throws {
    let dead = try FakeSocksServer.deadPort()
    let session = try await session(FakePorts(port: dead))

    let failure = await #expect(throws: URLError.self) {
      try await get(session, "http://\(host)/orgs")
    }

    // A resolver failure would be cannotFindHost: the name was never resolved here
    #expect(failure?.code != .cannotFindHost, "\(String(describing: failure))")
    #expect(failure?.code != .appTransportSecurityRequiresSecureConnection, "ATS refused it")
  }

  @Test(
    "a request through a working tunnel is answered, with the fixed headers and not the caller's")
  func tunnelAnswers() async throws {
    origin.enqueue(.init(200, body: Array("directory".utf8)))
    let proxy = try socks(tunnelling: true)
    let session = try await session(FakePorts(port: proxy.port))
    var request = URLRequest(url: URL(string: "http://\(host)/orgs")!)
    request.setValue("CFNetwork/9", forHTTPHeaderField: "User-Agent")
    request.setValue("sr-RS", forHTTPHeaderField: "Accept-Language")

    let (data, response) = try await session.data(for: request)

    #expect(String(decoding: data, as: UTF8.self) == "directory")
    #expect((response as? HTTPURLResponse)?.statusCode == 200)
    let seen = try await origin.takeRequest()
    #expect(seen.header("User-Agent") == "nyx")
    #expect(seen.header("Accept-Language") == "en")
    #expect(seen.header("Cookie") == nil)
    #expect(proxy.requests.count == 1)
  }

  // MARK: The allow-list

  @Test(
    "a request to a host that is not baked is refused before any connection, the proxy included")
  func notBakedRefused() async throws {
    let proxy = try socks()
    let session = try await session(FakePorts(port: proxy.port))

    for url in [
      "http://\(OnionFixtures.third)/orgs", "http://www.\(host)/orgs", "http://x.\(host)/orgs",
      "http://mediator.nyxchat.co/orgs", "http://127.0.0.1:\(origin.portNumber)/orgs",
      "http://localhost/orgs", "http://203.0.113.9/orgs",
    ] {
      #expect(await refusal(session, url) != nil, "\(url.prefix(24))")
    }

    #expect(proxy.requests.isEmpty)
    #expect(origin.requestCount == 0)
  }

  @Test("a request over https or to another port is refused")
  func httpsAndPortsRefused() async throws {
    let proxy = try socks()
    let session = try await session(FakePorts(port: proxy.port))

    for url in [
      "https://\(host)/orgs", "http://\(host):8080/orgs", "http://\(host):443/orgs",
      "https://\(host):80/orgs", "ftp://\(host)/orgs",
    ] {
      #expect(await refusal(session, url) != nil, "\(url.prefix(24))")
    }

    #expect(proxy.requests.isEmpty)
  }

  @Test("a WebSocket to the onion host takes the same path")
  func webSocketTakesSamePath() async throws {
    let proxy = try socks()
    let session = try await session(FakePorts(port: proxy.port))

    let task = try session.webSocketTask(with: URL(string: "ws://\(host)/ws")!)
    task.resume()
    await #expect(throws: (any Error).self) { try await task.receive() }

    let request = try #require(proxy.requests.first)
    #expect(request.host == host)
    #expect(request.addressType == 3)
    #expect(request.port == 80)
  }

  @Test("a WebSocket to a host that is not baked, or over wss, is refused")
  func webSocketRefused() async throws {
    let proxy = try socks()
    let session = try await session(FakePorts(port: proxy.port))

    for url in ["ws://mediator.nyxchat.co/ws", "wss://\(host)/ws", "ws://\(host):81/ws"] {
      #expect(throws: OnionDialRefusedError.self) {
        _ = try session.webSocketTask(with: URL(string: url)!)
      }
    }

    #expect(proxy.requests.isEmpty)
  }

  @Test("a redirect is not followed, not even to another baked host")
  func redirectNotFollowed() async throws {
    origin.enqueue(.init(302, headers: [("Location", "http://\(OnionFixtures.spare)/other")]))
    let proxy = try socks(tunnelling: true)
    let session = try await session(FakePorts(port: proxy.port))

    let (_, response) = try await get(session, "http://\(host)/orgs")

    #expect((response as? HTTPURLResponse)?.statusCode == 302)
    #expect(proxy.requests.count == 1)
    #expect(proxy.requests.first?.host == host)
  }

  @Test("a build with no onion host refuses every request")
  func noHostsRefuses() async throws {
    let session = try await session(FakePorts(port: try socks().port), hosts: .none)

    #expect(await refusal(session, "http://\(host)/orgs") != nil)
  }

  // MARK: The session

  @Test("a session of an ended Tor session refuses every request")
  func endedRefuses() async throws {
    let proxy = try socks()
    let ports = FakePorts(port: proxy.port)
    let session = try await session(ports)
    ports.end()

    #expect(await refusal(session, "http://\(host)/orgs") != nil)
    #expect(throws: OnionDialRefusedError.self) {
      _ = try session.webSocketTask(with: URL(string: "ws://\(host)/ws")!)
    }

    #expect(proxy.requests.isEmpty)
  }

  @Test("no session without a running Tor")
  func noSessionWithoutTor() async throws {
    let ports = FakePorts(port: 1)
    ports.end()

    await #expect(throws: TorNotRunningError.self) { try await session(ports) }
  }

  @Test("a blank isolation key is refused")
  func blankKey() async throws {
    await #expect(throws: TorIsolationKeyError.self) {
      try await session(FakePorts(port: 1), key: " ")
    }
  }

  // MARK: Nothing shared

  @Test("a session shares no cookies, cache or credentials, with another one or the app's")
  func nothingShared() async throws {
    let ports = FakePorts(ports: ["whistle-a": 1111, "whistle-b": 2222])
    let a = try await session(ports, key: "whistle-a")
    let b = try await session(ports, key: "whistle-b")

    #expect(a.urlSession !== b.urlSession)
    #expect(a.urlSession !== URLSession.shared)
    for session in [a, b] {
      let configuration = session.urlSession.configuration
      #expect(configuration.httpCookieStorage == nil)
      #expect(configuration.httpShouldSetCookies == false)
      #expect(configuration.urlCache == nil)
      #expect(configuration.urlCredentialStorage == nil)
      #expect(configuration.waitsForConnectivity == false)
      #expect(configuration.proxyConfigurations.count == 1)
    }
    #expect(a.port.number == 1111)
    #expect(b.port.number == 2222)
    #expect(String(describing: b.urlSession.configuration.proxyConfigurations[0]).contains("2222"))
  }

  @Test("the isolation key goes to the port opener as given")
  func keyAsGiven() async throws {
    let ports = FakePorts(port: 9)

    _ = try await session(ports, key: "did:peer:whistle")

    #expect(ports.opened == ["did:peer:whistle"])
  }

  @Test("release gives the port of the key back and ends its sessions")
  func release() async throws {
    let ports = FakePorts(port: 9)
    let http = TorHttp(ports: ports, onionHosts: OnionFixtures.hosts)
    let session = try await http.session(for: "did:peer:whistle")
    let other = try await http.session(for: "other")

    http.release("did:peer:whistle")

    #expect(ports.closed == ["did:peer:whistle"])
    #expect(await refusal(session, "http://\(host)/orgs") != nil)
    #expect(other.port.number == 9)
    #expect((try? other.prepare(URLRequest(url: URL(string: "http://\(host)/x")!))) != nil)
  }

  // MARK: The policy

  @Test("the refusal names no host, however the request is spelled")
  func refusalNamesNoHost() async throws {
    let session = try await session(FakePorts(port: 9))

    let error = await refusal(session, "http://secret.example/orgs")

    let reason = try #require(error).reason
    #expect(!reason.contains("secret.example"))
    #expect(!String(describing: error).contains("secret.example"))
  }

  // MARK: The SOCKS login (navia 2.4.0)

  @Test("a request logs in with the hex SHA-256 of the isolation key and the session's secret")
  func loginCarriesKeyAndSecret() async throws {
    let proxy = try socks()
    let session = try await session(FakePorts(port: proxy.port), key: "did:peer:whistle")

    await #expect(throws: (any Error).self) { try await get(session, "http://\(host)/orgs") }

    let login = try #require(proxy.logins.first)
    #expect(login.username == nativeIsolationKey("did:peer:whistle"))
    #expect(login.username.count == 64)
    #expect(login.password == FakeSocksServer.defaultSecret)
    #expect(proxy.refusals == 0)
    #expect(proxy.requests.count == 1)
  }

  @Test("two keys log in with two usernames, each on its own port")
  func twoKeysTwoUsernames() async throws {
    let first = try socks()
    let second = try socks()
    let ports = FakePorts(ports: ["whistle-a": first.port, "whistle-b": second.port])
    let a = try await session(ports, key: "whistle-a")
    let b = try await session(ports, key: "whistle-b")

    for session in [a, b] {
      await #expect(throws: (any Error).self) { try await get(session, "http://\(host)/orgs") }
    }

    #expect(first.logins.map(\.username) == [nativeIsolationKey("whistle-a")])
    #expect(second.logins.map(\.username) == [nativeIsolationKey("whistle-b")])
  }

  @Test("a port that wants another secret refuses the connection before any target is named")
  func wrongSecretRefused() async throws {
    let proxy = try FakeSocksServer(secret: String(repeating: "cd", count: 32))
    proxies.append(proxy)
    let session = try await session(FakePorts(port: proxy.port))

    await #expect(throws: (any Error).self) { try await get(session, "http://\(host)/orgs") }

    #expect(proxy.refusals >= 1)
    #expect(proxy.requests.isEmpty)
    #expect(proxy.logins.first?.password == FakeSocksServer.defaultSecret)
  }

  @Test("a restart gives the next session the new secret, and the old session is refused")
  func newSecretAfterRestart() async throws {
    let old = try socks()
    let first = FakePorts(port: old.port, secret: String(repeating: "11", count: 32))
    let oldSession = try await session(first)
    first.end()
    let renewed = try socks()
    let second = FakePorts(
      port: renewed.port, generation: 2, secret: String(repeating: "22", count: 32))
    let newSession = try await session(second)

    #expect(await refusal(oldSession, "http://\(host)/orgs") != nil)
    await #expect(throws: (any Error).self) { try await get(newSession, "http://\(host)/orgs") }

    #expect(old.requests.isEmpty && old.logins.isEmpty)
    #expect(renewed.logins.first?.password == String(repeating: "22", count: 32))
  }

  @Test("no session when the Tor session cannot give a login")
  func noLoginNoSession() async throws {
    let ports = FakePorts(port: 1)
    ports.failLogin()

    await #expect(throws: TorEngineError.self) { try await session(ports) }
  }

  @Test("a port number that is no port makes no session")
  func noPortNoSession() async throws {
    await #expect(throws: TorNotRunningError.self) { try await session(FakePorts(port: 0)) }
  }

  @Test("the login prints and reflects nothing of its username or secret")
  func loginIsNeverPrinted() async throws {
    let login = TorSocksLogin(username: "u-name", password: "the-secret")

    #expect(!String(describing: login).contains("the-secret"))
    #expect(!String(describing: login).contains("u-name"))
    #expect(!"\(login)".contains("the-secret"))
    var dumped = ""
    dump(login, to: &dumped)
    #expect(!dumped.contains("the-secret") && !dumped.contains("u-name"))
  }
}
