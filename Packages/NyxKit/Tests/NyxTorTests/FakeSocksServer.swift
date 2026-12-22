import Darwin
import Foundation
import os

/// A SOCKS5 proxy on 127.0.0.1 for the tests, with the rules of navia-tor's port (2.4.0): the
/// username/password method (RFC 1929) only, with the session's secret as the password and a
/// non-empty username, CONNECT only, and the target as the client sent it (address type 3, a name)
/// is recorded before it is answered. A client that offers no login, or a wrong one, is refused
/// before it can name a target. With an `origin` it then tunnels to that local port; without
/// one it answers "host unreachable", as navia-tor does while Tor is not ready. The port of
/// nyx-android's `FakeSocksServer`, over blocking sockets on their own threads.
final class FakeSocksServer: @unchecked Sendable {
  /// A CONNECT as received: the address type byte, the target name or address, and the port.
  struct Request: Sendable, Equatable {
    let addressType: UInt8
    let host: String
    let port: UInt16
  }

  private let listenFd: Int32
  /// The login of one connection as the client sent it.
  struct Login: Sendable, Equatable {
    let username: String
    let password: String
  }

  /// The secret a port of a test shares with `FakePorts`, unless a test gives another.
  static let defaultSecret = String(repeating: "ab", count: 32)

  private let origin: UInt16?
  private let secret: String
  private let state = OSAllocatedUnfairLock(
    initialState: (requests: [Request](), logins: [Login](), refused: 0, closed: false))

  /// The port clients dial.
  let port: UInt16

  var requests: [Request] { state.withLock { $0.requests } }

  /// Every login a client sent, accepted or not, in the order they came.
  var logins: [Login] { state.withLock { $0.logins } }

  /// How many connections were refused before they named a target: no login method, or a login
  /// that is wrong.
  var refusals: Int { state.withLock { $0.refused } }

  init(origin: UInt16? = nil, secret: String = FakeSocksServer.defaultSecret) throws {
    self.origin = origin
    self.secret = secret
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    var reuse: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
    var address = Self.loopback(port: 0)
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bound == 0, listen(fd, 50) == 0 else {
      Darwin.close(fd)
      throw POSIXError(.EADDRINUSE)
    }
    var assigned = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &assigned) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
    }
    listenFd = fd
    port = UInt16(bigEndian: assigned.sin_port)
    Thread.detachNewThread { [self] in acceptLoop() }
  }

  func close() {
    state.withLock { $0.closed = true }
  }

  deinit {
    Darwin.close(listenFd)
  }

  private var isClosed: Bool { state.withLock { $0.closed } }

  /// A loopback port that nothing listens on: bound once, then released.
  static func deadPort() throws -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    defer { Darwin.close(fd) }
    var address = loopback(port: 0)
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bound == 0 else { throw POSIXError(.EADDRINUSE) }
    var assigned = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &assigned) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
    }
    return UInt16(bigEndian: assigned.sin_port)
  }

  private static func loopback(port: UInt16) -> sockaddr_in {
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
    return address
  }

  private func acceptLoop() {
    while !isClosed {
      var descriptor = pollfd(fd: listenFd, events: Int16(POLLIN), revents: 0)
      guard poll(&descriptor, 1, 100) > 0 else { continue }
      let client = accept(listenFd, nil, nil)
      if client < 0 { continue }
      Thread.detachNewThread { [self] in
        serve(client)
        Darwin.close(client)
      }
    }
  }

  private func serve(_ client: Int32) {
    guard let greeting = read(client, 2), greeting[0] == 5 else { return }
    guard let methods = read(client, Int(greeting[1])) else { return }
    guard methods.contains(2) else {
      state.withLock { $0.refused += 1 }
      write(client, [5, 0xFF])
      return
    }
    write(client, [5, 2])
    guard login(client) else { return }
    guard let head = read(client, 4), head[0] == 5 else { return }
    let command = head[1]
    let host: String
    switch head[3] {
    case 3:
      guard let length = read(client, 1), let name = read(client, Int(length[0])) else { return }
      host = String(decoding: name, as: UTF8.self)
    case 1:
      guard let octets = read(client, 4) else { return }
      host = octets.map(String.init).joined(separator: ".")
    case 4:
      guard let octets = read(client, 16) else { return }
      host = octets.map { String(format: "%02x", $0) }.joined()
    default: return
    }
    guard let portBytes = read(client, 2) else { return }
    let target = UInt16(portBytes[0]) << 8 | UInt16(portBytes[1])
    state.withLock { $0.requests.append(Request(addressType: head[3], host: host, port: target)) }
    guard command == 1, let origin, let upstream = Self.connect(to: origin) else {
      write(client, [5, 4, 0, 1, 0, 0, 0, 0, 0, 0])
      return
    }
    defer { Darwin.close(upstream) }
    write(client, [5, 0, 0, 1, 0, 0, 0, 0, 0, 0])
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      Self.relay(from: client, to: upstream)
      shutdown(upstream, SHUT_WR)
      done.signal()
    }
    Self.relay(from: upstream, to: client)
    shutdown(client, SHUT_WR)
    _ = done.wait(timeout: .now() + 1)
  }

  /// The RFC 1929 exchange: true when the client logged in with the secret.
  private func login(_ client: Int32) -> Bool {
    guard let head = read(client, 2), head[0] == 1,
      let user = read(client, Int(head[1])), let lengthByte = read(client, 1),
      let pass = read(client, Int(lengthByte[0]))
    else { return false }
    let login = Login(
      username: String(decoding: user, as: UTF8.self),
      password: String(decoding: pass, as: UTF8.self))
    state.withLock { $0.logins.append(login) }
    guard !user.isEmpty, login.password == secret else {
      state.withLock { $0.refused += 1 }
      write(client, [1, 1])
      return false
    }
    write(client, [1, 0])
    return true
  }

  private static func connect(to port: UInt16) -> Int32? {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var address = loopback(port: port)
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    if connected != 0 {
      Darwin.close(fd)
      return nil
    }
    return fd
  }

  private static func relay(from source: Int32, to sink: Int32) {
    var buffer = [UInt8](repeating: 0, count: 16 * 1024)
    while true {
      let count = Darwin.read(source, &buffer, buffer.count)
      if count <= 0 { return }
      var sent = 0
      while sent < count {
        let written = buffer.withUnsafeBytes { bytes in
          bytes.baseAddress.map { Darwin.write(sink, $0 + sent, count - sent) } ?? -1
        }
        if written <= 0 { return }
        sent += written
      }
    }
  }

  private func read(_ fd: Int32, _ count: Int) -> [UInt8]? {
    var out = [UInt8](repeating: 0, count: count)
    var got = 0
    while got < count {
      let n = out.withUnsafeMutableBytes { bytes in
        bytes.baseAddress.map { Darwin.read(fd, $0 + got, count - got) } ?? -1
      }
      if n <= 0 { return nil }
      got += n
    }
    return out
  }

  private func write(_ fd: Int32, _ bytes: [UInt8]) {
    _ = bytes.withUnsafeBytes { raw in
      raw.baseAddress.map { Darwin.write(fd, $0, bytes.count) }
    }
  }
}
