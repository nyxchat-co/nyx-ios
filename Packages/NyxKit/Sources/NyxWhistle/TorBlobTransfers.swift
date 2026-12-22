import Foundation
import NyxAttachments
import NyxBlobCrypto
import NyxOnion
import NyxTor
import os

/// The next onion host a whistle account's transfers dial, shared by the account's lane: moved on
/// when a host did not answer.
final class OnionHostIndex: Sendable {
  private let value = OSAllocatedUnfairLock(initialState: 0)

  var current: Int { value.withLock { $0 } }

  func advance() {
    value.withLock { $0 &+= 1 }
  }
}

/// How many transfers of one account are in flight, and the end of the last one: a mailbox's
/// transfers have an isolation key of their own, whose port goes back when none is left, never under
/// one that is running.
final class InFlight: Sendable {
  private let count = OSAllocatedUnfairLock(initialState: 0)
  private let release: (@Sendable () -> Void)?

  init(release: (@Sendable () -> Void)? = nil) {
    self.release = release
  }

  func begin() {
    count.withLock { $0 += 1 }
  }

  /// The release runs under the count's lock, so a transfer that begins meanwhile waits for it and
  /// opens a new port after.
  func end() {
    count.withLock { count in
      count -= 1
      if count == 0 { release?() }
    }
  }
}

/// Where the relay object of a grant is on the mediator's onion service:
/// `http://<onion host>/blob/v1/<handle>`, on the host the lane is using now (`hostIndex`, in the
/// order the build lists the hosts). The handle is checked against its pattern first, and the host
/// is never taken from a grant, as for the clearnet relay (`BlobUrlPolicy`); `TorSession` then
/// admits only a baked onion host on port 80.
struct OnionBlobUrls: BlobRelayUrls {
  let hosts: OnionHosts
  let hostIndex: OnionHostIndex

  func relayUrl(_ handle: String) -> URL? {
    guard BlobUrlPolicy.isRelayHandle(handle), !hosts.isEmpty else { return nil }
    let host = hosts.hosts[
      ((hostIndex.current % hosts.hosts.count) + hosts.hosts.count) % hosts.hosts.count]
    var components = URLComponents()
    components.scheme = "http"
    components.host = host
    components.percentEncodedPath = "/blob/v1/\(handle)"
    return components.url
  }
}

/// A `TorSession` as what `BlobHttpClient` sends through: the request goes to Tor, its body is not
/// read until the client asks.
struct TorBlobSender: BlobRequestSender {
  let session: TorSession

  func start(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
    let (bytes, response) = try await session.bytes(for: request)
    guard let response = response as? HTTPURLResponse else {
      bytes.task.cancel()
      throw URLError(.badServerResponse)
    }
    return (bytes, response)
  }
}

/// The blob transfers of one whistle account (`docs/protocols/attachments.md`): the calls of
/// `BlobHttpClient`, made through Tor to the mediator's onion relay and never on the clearnet
/// client the main account uses.
///
/// - **Only Tor.** Each call builds its sender from `newSender`, which is `TorHttp`'s session for
///   the whistle's isolation key in the app: a SOCKS port of Tor, remote DNS, no redirect, fixed
///   headers and a policy that lets only a baked onion host through. A Tor that does not run is a
///   network failure of that call, not a fallback to another route.
/// - **At most `places` in flight.** The onion relay gives an account 2 places, an upload and a
///   download, and answers a third `503` (`DEPLOYMENT.md`, "Blobs on the onion listener"). Every
///   call takes one place for as long as it runs, so no more than two transfers of this account
///   are in flight, whatever the items and passes above ask.
/// - **Only while the whistle is open.** `isOpen` is read at every call, and again once a place is
///   taken: a whistle that is closed, or gone, sends nothing and is `BlobHttpFailure.refused`, for
///   good, whatever target an item stored or grant it holds. The call would otherwise open a Tor
///   port for the account the whistle retired and dial as it.
/// - **Only in the foreground.** A call made while `foreground` says the app is hidden sends
///   nothing and fails as a network failure, which the transfer layer reads as a try for later.
/// - **A dead host is left.** A network failure or a timeout moves the lane to the next onion host,
///   so a host that does not answer is followed by the one that may.
final class TorBlobTransfers: BlobUploads, BlobDownloads, Sendable {
  /// The transfers an onion account may have in flight: an upload and a download.
  static let places = 2

  private let newSender: @Sendable () async throws -> any BlobRequestSender
  private let urls: any BlobRelayUrls
  private let slots: Places
  private let foreground: @Sendable () -> Bool
  private let hostIndex: OnionHostIndex
  private let isOpen: @Sendable () async throws -> Bool
  private let inFlight: InFlight

  init(
    newSender: @escaping @Sendable () async throws -> any BlobRequestSender,
    urls: any BlobRelayUrls,
    slots: Places,
    foreground: @escaping @Sendable () -> Bool,
    hostIndex: OnionHostIndex,
    isOpen: @escaping @Sendable () async throws -> Bool,
    inFlight: InFlight = InFlight()
  ) {
    self.inFlight = inFlight
    self.newSender = newSender
    self.urls = urls
    self.slots = slots
    self.foreground = foreground
    self.hostIndex = hostIndex
    self.isOpen = isOpen
  }

  func put(target: BlobTarget, ciphertextSize: Int64, file: URL, offset: Int64, length: Int64)
    async throws -> BlobPutResult
  {
    try await placed(
      failed: { .failed($0) }, failureOf: Self.failureOf,
      call: { client in
        try await client.put(
          target: target, ciphertextSize: ciphertextSize, file: file, offset: offset,
          length: length)
      })
  }

  func queryUpload(target: BlobTarget, ciphertextSize: Int64) async throws -> BlobPutResult {
    try await placed(
      failed: { .failed($0) }, failureOf: Self.failureOf,
      call: { client in
        try await client.queryUpload(target: target, ciphertextSize: ciphertextSize)
      })
  }

  func get(
    target: BlobTarget, blobId: String, ciphertextSize: Int64, offset: Int64, sink: any BlobByteSink
  ) async throws -> BlobGetResult {
    try await placed(
      failed: { .failed($0) }, failureOf: Self.failureOf,
      call: { client in
        try await client.get(
          target: target, blobId: blobId, ciphertextSize: ciphertextSize, offset: offset,
          sink: sink)
      })
  }

  private static func failureOf(_ result: BlobPutResult) -> BlobHttpFailure? {
    if case .failed(let failure) = result { failure } else { nil }
  }

  private static func failureOf(_ result: BlobGetResult) -> BlobHttpFailure? {
    if case .failed(let failure) = result { failure } else { nil }
  }

  private func placed<Result: Sendable>(
    failed: (BlobHttpFailure) -> Result,
    failureOf: (Result) -> BlobHttpFailure?,
    call: (BlobHttpClient) async throws -> Result
  ) async throws -> Result {
    if try await !isOpen() { return failed(.refused) }
    if !foreground() { return failed(.network) }
    return try await slots.withPlace {
      // The whistle may have been closed, or the app hidden, while the call waited for a place
      if try await !isOpen() { return failed(.refused) }
      if !foreground() { return failed(.network) }
      inFlight.begin()
      defer { inFlight.end() }
      let sender: any BlobRequestSender
      do {
        sender = try await newSender()
      } catch is TorNotRunningError {
        return failed(.network)
      } catch is TorEngineError {
        return failed(.network)
      }
      let result = try await call(BlobHttpClient(sender: sender, urls: urls))
      if let failure = failureOf(result), failure == .network || failure == .timeout {
        hostIndex.advance()
      }
      return result
    }
  }
}
