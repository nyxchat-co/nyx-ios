import Darwin
import Foundation
import NyxOnion
import os

/// An internet address as the link preview resolver hands it on: four bytes for IPv4, sixteen for
/// IPv6, most significant first. An IPv4-mapped IPv6 address stays 16 bytes; `GuardedDns.isRefused`
/// reads the IPv4 inside it.
struct IPAddress: Sendable, Hashable {
  let bytes: [UInt8]
}

/// Why a link preview request ended without a page. Fixed texts only: nothing here carries a host,
/// an address or a URL.
enum LinkFetchError: Error, Sendable, Equatable {
  /// The name resolved to nothing, or to an address a page on the internet has no business at.
  case addressRefused
  /// The name could not be resolved.
  case unresolved
  /// No connection to any of the addresses was made.
  case connectFailed
  /// The server's certificate does not vouch for the host.
  case untrusted
  /// The server's answer is not one this client reads.
  case malformedResponse
  /// The head of the answer is longer than the cap.
  case headTooLarge
  /// The body is coded in a way this client does not read (`Content-Encoding`).
  case unsupportedEncoding
  /// The connection ended before the answer did.
  case truncated
  /// A read, the head or the whole call took longer than its limit.
  case timedOut
}

/// Turns a host name into the addresses it points at: the system's resolver outside tests.
protocol HostResolver: Sendable {
  func resolve(_ host: String) async throws -> [IPAddress]
}

/// The system's answer for a host name, over `getaddrinfo`, in the order it gives them, without
/// repeats. A caller that is cancelled stops waiting at once; the lookup itself runs on.
struct SystemHostResolver: HostResolver {
  func resolve(_ host: String) async throws -> [IPAddress] {
    let reply = SingleReply<[IPAddress]>()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        reply.install(continuation)
        DispatchQueue.global(qos: .userInitiated).async {
          reply.resume(with: Result { try Self.lookup(host) })
        }
      }
    } onCancel: {
      reply.resume(with: .failure(CancellationError()))
    }
  }

  private static func lookup(_ host: String) throws -> [IPAddress] {
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = SOCK_STREAM
    var found: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, &hints, &found) == 0, let first = found else {
      throw LinkFetchError.unresolved
    }
    defer { freeaddrinfo(first) }
    var addresses: [IPAddress] = []
    var cursor: UnsafeMutablePointer<addrinfo>? = first
    while let entry = cursor {
      if let sockaddr = entry.pointee.ai_addr {
        switch Int32(sockaddr.pointee.sa_family) {
        case AF_INET:
          let address = sockaddr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) }
          }
          append(IPAddress(bytes: address), to: &addresses)
        case AF_INET6:
          let address = sockaddr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
            withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }
          }
          append(IPAddress(bytes: address), to: &addresses)
        default:
          break
        }
      }
      cursor = entry.pointee.ai_next
    }
    return addresses
  }

  private static func append(_ address: IPAddress, to addresses: inout [IPAddress]) {
    if !addresses.contains(address) { addresses.append(address) }
  }
}

/// A continuation that is resumed by the first of its callers and ignored by the rest.
private final class SingleReply<Value: Sendable>: Sendable {
  private struct State: Sendable {
    var continuation: CheckedContinuation<Value, any Error>?
    var result: Result<Value, any Error>?
    var done = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  func install(_ continuation: CheckedContinuation<Value, any Error>) {
    let ready = state.withLock { state -> Result<Value, any Error>? in
      if let result = state.result {
        state.done = true
        return result
      }
      state.continuation = continuation
      return nil
    }
    if let ready { continuation.resume(with: ready) }
  }

  func resume(with result: Result<Value, any Error>) {
    let continuation = state.withLock { state -> CheckedContinuation<Value, any Error>? in
      guard !state.done, state.result == nil else { return nil }
      guard let continuation = state.continuation else {
        state.result = result
        return nil
      }
      state.done = true
      state.continuation = nil
      return continuation
    }
    continuation?.resume(with: result)
  }
}

/// The resolver of the link preview client: the answer of `delegate`, refused whole when any
/// address in it is one a page on the internet has no business at (`docs/protocols/whistles.md`,
/// "Messages, receipts and the ratchet"). Without it, a link such as `https://router.lan/` or a
/// name that resolves to `127.0.0.1` would make the sender's own phone send a request into its
/// network. Nyx-android's `GuardedDns`.
///
/// Refused, for IPv4 and for the IPv4 inside an IPv4-mapped, IPv4-compatible, NAT64 or 6to4 IPv6
/// address alike:
/// - this network and the unspecified address (`0.0.0.0/8`, `::`), loopback (`127/8`, `::1`);
/// - private ranges (`10/8`, `172.16/12`, `192.168/16`) and IPv6 unique local (`fc00::/7`), plus
///   the deprecated site-local `fec0::/10`;
/// - link-local (`169.254/16`, `fe80::/10`);
/// - carrier-grade NAT (`100.64/10`);
/// - multicast (`224/4`, `ff00::/8`) and the reserved `240/4`, which holds the broadcast address;
/// - the documentation, benchmarking and protocol-assignment blocks, which route nowhere.
///
/// One address in a refused range refuses the name, since the client may try any of them. The
/// error names no host.
struct GuardedDns: HostResolver {
  private let delegate: any HostResolver

  init(delegate: any HostResolver) {
    self.delegate = delegate
  }

  func resolve(_ host: String) async throws -> [IPAddress] {
    // A `.onion` name goes to the phone's DNS server only if asked: it is not (Android's
    // `NoOnionDns`, ahead of the delegate in the same chain)
    if OnionHosts.isOnionName(host) { throw LinkFetchError.addressRefused }
    let addresses = try await delegate.resolve(host)
    if addresses.isEmpty || addresses.contains(where: Self.isRefused) {
      throw LinkFetchError.addressRefused
    }
    return addresses
  }

  /// Whether a request to `address` is refused. An address of any length but four or sixteen
  /// bytes is.
  static func isRefused(_ address: IPAddress) -> Bool {
    switch address.bytes.count {
    case 4: isRefusedV4(address.bytes)
    case 16: isRefusedV6(address.bytes)
    default: true
    }
  }

  private static func isRefusedV4(_ bytes: [UInt8]) -> Bool {
    let a = bytes[0]
    let b = bytes[1]
    let c = bytes[2]
    switch (a, b, c) {
    case (0, _, _), (10, _, _), (127, _, _): return true
    case (100, 64...127, _): return true
    case (169, 254, _): return true
    case (172, 16...31, _): return true
    case (192, 168, _): return true
    case (192, 0, 0), (192, 0, 2): return true
    case (198, 18, _), (198, 19, _): return true
    case (198, 51, 100): return true
    case (203, 0, 113): return true
    case (224..., _, _): return true
    default: return false
    }
  }

  private static func isRefusedV6(_ bytes: [UInt8]) -> Bool {
    let first = bytes[0]
    let second = bytes[1]
    // fc00::/7 unique local, fe80::/10 link-local, fec0::/10 site-local, ff00::/8 multicast
    if first & 0xFE == 0xFC { return true }
    if first == 0xFE && second & 0x80 != 0 { return true }
    if first == 0xFF { return true }
    // 2001:db8::/32 documentation
    if first == 0x20 && second == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 { return true }
    // ::ffff:a.b.c.d mapped and ::a.b.c.d compatible: the IPv4 inside decides
    if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
      return isRefusedV4(Array(bytes[12..<16]))
    }
    if bytes[0..<12].allSatisfy({ $0 == 0 }) { return isRefusedV4(Array(bytes[12..<16])) }
    // 64:ff9b::/96 NAT64: the IPv4 inside decides; 64:ff9b:1::/48 is local-use, refused whole
    if first == 0x00 && second == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B {
      let local = bytes[4] == 0 && bytes[5] == 1
      return local || isRefusedV4(Array(bytes[12..<16]))
    }
    // 2002::/16 6to4: the IPv4 in bytes 2..5 decides
    if first == 0x20 && second == 0x02 { return isRefusedV4(Array(bytes[2..<6])) }
    return false
  }
}
