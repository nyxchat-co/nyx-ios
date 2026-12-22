import Foundation
import NyxAttachments
import NyxBlobCrypto
import NyxOnion
import NyxTestSupport
import Testing
import os

@testable import NyxTor
@testable import NyxWhistle

/// The blob transfers of one whistle account: the calls of `BlobHttpClient` through Tor to the
/// mediator's onion relay, two at a time, in the foreground, while the whistle is open. The port of
/// nyx-android's `TorBlobTransfersTest`. No byte goes anywhere: the sender is a fake that records
/// the request it is given and fails it, or waits.
@Suite(.timeLimit(.minutes(1)))
struct TorBlobTransfersTests {
  static let handle = "Zq3k_9LmNoPqRsTuVwXy12"
  static let token = "ls4mZPN6trddg7k7TcC_39Rly5d0VH5zWJ1BNJo8lEo"
  static let hosts = [
    "fc5cbqcbiwv3tdg4gt57zrsagc776cg4xsrfsprjg4lbhmouniuc6iid.onion",
    "udqdm3b4sz3rjn272qojdnnzvoi7qhmucpa3drjzmncxfas26x5efuid.onion",
  ]
  static let ciphertextSize: Int64 = 1_000

  let sender = RecordingSender()
  let hostIndex = OnionHostIndex()
  let foreground = OSAllocatedUnfairLock(initialState: true)
  let open = OSAllocatedUnfairLock(initialState: true)
  let built = OSAllocatedUnfairLock(initialState: 0)
  let torError = OSAllocatedUnfairLock<(any Error)?>(initialState: nil)
  let folder = TemporaryFolder()
  let file: URL

  init() throws {
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    file = folder.url.appending(path: "ciphertext")
    try Data(count: Int(Self.ciphertextSize)).write(to: file)
  }

  /// The transfers over `hosts`, building a sender at each call.
  func makeTransfers(hosts: [String] = TorBlobTransfersTests.hosts) throws -> TorBlobTransfers {
    let sender = sender
    let built = built
    let torError = torError
    let foreground = foreground
    let open = open
    return TorBlobTransfers(
      newSender: {
        built.withLock { $0 += 1 }
        if let error = torError.withLock({ $0 }) { throw error }
        return sender
      },
      urls: OnionBlobUrls(
        hosts: try OnionHosts.parse(hosts.joined(separator: ",")), hostIndex: hostIndex),
      slots: Places(TorBlobTransfers.places), foreground: { foreground.withLock { $0 } },
      hostIndex: hostIndex, isOpen: { open.withLock { $0 } })
  }

  func put(_ transfers: TorBlobTransfers) async throws -> BlobPutResult {
    try await transfers.put(
      target: .relay(handle: Self.handle, token: Self.token), ciphertextSize: Self.ciphertextSize,
      file: file, offset: 0, length: Self.ciphertextSize)
  }

  @Test("should PUT to the relay path on the onion host, on the sender it built for the call")
  func putsToTheOnionHost() async throws {
    let result = try await put(try makeTransfers())

    #expect(result == .failed(.network))
    let request = try #require(sender.requests.first)
    #expect(request.httpMethod == "PUT")
    #expect(request.url?.absoluteString == "http://\(Self.hosts[0])/blob/v1/\(Self.handle)")
    #expect(built.withLock { $0 } == 1)
  }

  @Test("should build a sender for each call, so a call never reuses a port of another")
  func buildsOneSenderPerCall() async throws {
    let transfers = try makeTransfers()

    _ = try await put(transfers)
    _ = try await put(transfers)

    #expect(built.withLock { $0 } == 2)
  }

  @Test("should send nothing when the build lists no onion host")
  func sendsNothingWithoutHosts() async throws {
    let result = try await put(try makeTransfers(hosts: []))

    #expect(result == .failed(.refused))
    #expect(sender.requests.isEmpty)
  }

  @Test(
    "should fail a call as a network failure when Tor does not run, on no other route",
    arguments: [TorNotRunningError() as any Error, TorEngineError(code: "too_many_ports")])
  func failsAsNetworkWhenTorIsDown(error: any Error) async throws {
    torError.withLock { $0 = error }

    let result = try await put(try makeTransfers())

    #expect(result == .failed(.network))
    #expect(sender.requests.isEmpty)
  }

  @Test("should move to the next onion host after a network failure, and round and round")
  func movesToTheNextHost() async throws {
    let transfers = try makeTransfers()

    for _ in 0..<3 { _ = try await put(transfers) }

    #expect(
      sender.requests.compactMap { $0.url?.host(percentEncoded: false) }
        == [Self.hosts[0], Self.hosts[1], Self.hosts[0]])
  }

  @Test("should have no more than two transfers of an account in flight")
  func twoPlaces() async throws {
    // Given - senders that wait to be let go
    sender.hold()
    let transfers = try makeTransfers()
    let calls = (0..<3).map { _ in Task { try await put(transfers) } }

    // Then - two reached the sender and the third waits for a place
    #expect(await waitUntil { sender.waiting == 2 })
    try await Task.sleep(for: .milliseconds(50))
    #expect(sender.inFlight == 2)
    #expect(sender.started == 2)

    // When - one ends
    sender.release(1)

    // Then - the third takes its place
    #expect(await waitUntil { sender.started == 3 })
    sender.release(2)
    for call in calls { _ = try await call.value }
    #expect(sender.maxInFlight == 2)
  }

  @Test("should send nothing, and build no sender, while the app is in the background")
  func sendsNothingInTheBackground() async throws {
    foreground.withLock { $0 = false }

    let result = try await put(try makeTransfers())

    #expect(result == .failed(.network))
    #expect(built.withLock { $0 } == 0)
    #expect(sender.requests.isEmpty)
  }

  @Test("should send nothing from a call that waited for a place and found the app hidden")
  func hiddenWhileWaiting() async throws {
    sender.hold()
    let transfers = try makeTransfers()
    let first = (0..<2).map { _ in Task { try await put(transfers) } }
    #expect(await waitUntil { sender.waiting == 2 })
    let waiting = Task { try await put(transfers) }
    try await Task.sleep(for: .milliseconds(50))

    foreground.withLock { $0 = false }
    sender.release(2)
    for call in first { _ = try await call.value }

    #expect(try await waiting.value == .failed(.network))
    #expect(sender.started == 2)
  }

  @Test("should send nothing, and build no sender, for a whistle that is closed")
  func closedWhistle() async throws {
    open.withLock { $0 = false }
    let transfers = try makeTransfers()

    let put = try await put(transfers)
    let get = try await transfers.get(
      target: .relay(handle: Self.handle, token: Self.token), blobId: "0m2JeFP9JgrI1NtrYYWwSg",
      ciphertextSize: Self.ciphertextSize, offset: 0, sink: DiscardingSink())

    #expect(put == .failed(.refused))
    #expect(get == .failed(.refused))
    #expect(built.withLock { $0 } == 0)
    #expect(sender.requests.isEmpty)
  }

  @Test("should send nothing from a call that waited for a place and found the whistle closed")
  func closedWhileWaiting() async throws {
    sender.hold()
    let transfers = try makeTransfers()
    let first = (0..<2).map { _ in Task { try await put(transfers) } }
    #expect(await waitUntil { sender.waiting == 2 })
    let waiting = Task { try await put(transfers) }
    try await Task.sleep(for: .milliseconds(50))

    open.withLock { $0 = false }
    sender.release(2)
    for call in first { _ = try await call.value }

    #expect(try await waiting.value == .failed(.refused))
    #expect(sender.started == 2)
  }

  @Test("should name a relay object by its handle on the listed onion host, and refuse any other")
  func namesRelayObjects() throws {
    let urls = OnionBlobUrls(
      hosts: try OnionHosts.parse(Self.hosts.joined(separator: ",")), hostIndex: hostIndex)

    #expect(
      urls.relayUrl(Self.handle)?.absoluteString == "http://\(Self.hosts[0])/blob/v1/\(Self.handle)"
    )
    for handle in ["", "short", "../../etc/passwd", Self.handle + "x", "Zq3k_9LmNoPqRsTuVwXy1!"] {
      #expect(urls.relayUrl(handle) == nil, "\(handle)")
    }
  }

  @Test("should follow the host index over the listed hosts, and give no url without a host")
  func followsTheHostIndex() throws {
    let urls = OnionBlobUrls(
      hosts: try OnionHosts.parse(Self.hosts.joined(separator: ",")), hostIndex: hostIndex)

    var named: [String?] = []
    for _ in 0..<3 {
      named.append(urls.relayUrl(Self.handle)?.host(percentEncoded: false))
      hostIndex.advance()
    }

    #expect(named == [Self.hosts[0], Self.hosts[1], Self.hosts[0]])
    #expect(OnionBlobUrls(hosts: .none, hostIndex: hostIndex).relayUrl(Self.handle) == nil)
  }
}

/// A sender that records each request and fails it as a connection that did not open, or, when
/// told to hold, waits to be let go first.
final class RecordingSender: BlobRequestSender {
  private struct State {
    var requests: [URLRequest] = []
    var inFlight = 0
    var maxInFlight = 0
    var holding = false
    var released = 0
    var waiters: [CheckedContinuation<Void, Never>] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var requests: [URLRequest] { state.withLock { $0.requests } }
  var started: Int { state.withLock { $0.requests.count } }
  var inFlight: Int { state.withLock { $0.inFlight } }

  /// The calls held, waiting to be let go.
  var waiting: Int { state.withLock { $0.waiters.count } }
  var maxInFlight: Int { state.withLock { $0.maxInFlight } }

  /// Makes each call wait until `release(_:)` lets it go.
  func hold() { state.withLock { $0.holding = true } }

  func release(_ count: Int) {
    let waiters = state.withLock { state in
      let freed = Array(state.waiters.prefix(count))
      state.waiters.removeFirst(freed.count)
      return freed
    }
    for waiter in waiters { waiter.resume() }
  }

  func start(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
    let holding = state.withLock { state in
      state.requests.append(request)
      state.inFlight += 1
      state.maxInFlight = max(state.maxInFlight, state.inFlight)
      return state.holding
    }
    defer { state.withLock { $0.inFlight -= 1 } }
    if holding {
      await withCheckedContinuation { continuation in
        state.withLock { $0.waiters.append(continuation) }
      }
    }
    throw URLError(.cannotConnectToHost)
  }
}

/// A sink that takes every byte and keeps none.
struct DiscardingSink: BlobByteSink {
  func write(_ bytes: UnsafeRawBufferPointer) throws {}
}
