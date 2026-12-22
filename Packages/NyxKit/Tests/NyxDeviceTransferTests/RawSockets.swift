import Darwin
import Foundation

/// A peer on a BSD socket, independent of Network.framework and of the transfer code: the tests
/// play the other phone, or a stranger, with it. Every call has a real-time limit, so a test that
/// waits for a closed connection fails instead of hanging.
final class RawPeer: @unchecked Sendable {
  enum Read: Equatable {
    case data([UInt8])
    case end
    case timeout
  }

  struct Failure: Error, CustomStringConvertible {
    let description: String
  }

  private var descriptor: Int32

  /// Connects to `host`:`port`, 127.0.0.1 unless a test names another address of the machine.
  ///
  /// - Throws: when the connection is refused or times out.
  init(port: UInt16, host: UInt32 = 0x7F00_0001) throws {
    descriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw Failure(description: "socket") }
    var address = Self.address(port: port, host: host)
    let result = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard result == 0 else {
      let code = errno
      Darwin.close(descriptor)
      descriptor = -1
      throw Failure(description: "connect: errno \(code)")
    }
    var noDelay: Int32 = 1
    setsockopt(descriptor, IPPROTO_TCP, TCP_NODELAY, &noDelay, socklen_t(MemoryLayout<Int32>.size))
    var noSignal: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
  }

  fileprivate init(accepted descriptor: Int32) {
    self.descriptor = descriptor
    var noSignal: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
  }

  deinit { close() }

  fileprivate static func address(port: UInt16, host: UInt32 = 0x7F00_0001) -> sockaddr_in {
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = host.bigEndian
    return address
  }

  /// Writes every byte.
  ///
  /// - Returns: false when the connection refused them.
  @discardableResult
  func send(_ bytes: [UInt8]) -> Bool {
    var offset = 0
    while offset < bytes.count {
      let written = bytes[offset...].withUnsafeBytes {
        Darwin.send(descriptor, $0.baseAddress, $0.count, 0)
      }
      if written <= 0 { return false }
      offset += written
    }
    return true
  }

  /// The next bytes, at most `limit`, within `timeout` seconds: `end` for the end of the stream
  /// and for a reset.
  func read(limit: Int = 4096, timeout: TimeInterval = 3) -> Read {
    var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
    let ready = poll(&poller, 1, Int32(timeout * 1000))
    if ready == 0 { return .timeout }
    if ready < 0 { return .end }
    var buffer = [UInt8](repeating: 0, count: limit)
    let count = recv(descriptor, &buffer, limit, 0)
    return count > 0 ? .data(Array(buffer[..<count])) : .end
  }

  /// Exactly `count` bytes, or nil when the stream ends or `timeout` passes first.
  func read(exactly count: Int, timeout: TimeInterval = 5) -> [UInt8]? {
    var bytes: [UInt8] = []
    while bytes.count < count {
      guard case .data(let chunk) = read(limit: count - bytes.count, timeout: timeout) else {
        return nil
      }
      bytes += chunk
    }
    return bytes
  }

  /// Every byte up to the end of the stream, or nil when `timeout` passes between two reads.
  func readToEnd(timeout: TimeInterval = 10) -> [UInt8]? {
    var bytes: [UInt8] = []
    while true {
      switch read(limit: 65_536, timeout: timeout) {
      case .data(let chunk): bytes += chunk
      case .end: return bytes
      case .timeout: return nil
      }
    }
  }

  /// One handshake frame: its length, then its payload.
  func readFrame(timeout: TimeInterval = 5) -> [UInt8]? {
    guard let header = read(exactly: 4, timeout: timeout) else { return nil }
    let length = header.reduce(0) { ($0 << 8) | Int($1) }
    return read(exactly: length, timeout: timeout)
  }

  /// Ends the sending half.
  func shutdownSending() { shutdown(descriptor, SHUT_WR) }

  func close() {
    guard descriptor >= 0 else { return }
    Darwin.close(descriptor)
    descriptor = -1
  }
}

/// A listener on a BSD socket at 127.0.0.1: the other phone's side of a connection.
final class RawListener: @unchecked Sendable {
  private var descriptor: Int32
  let port: UInt16

  /// Listens on an ephemeral port.
  init() throws {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw RawPeer.Failure(description: "socket") }
    var address = RawPeer.address(port: 0)
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bound == 0, listen(fd, 8) == 0 else {
      Darwin.close(fd)
      throw RawPeer.Failure(description: "bind or listen")
    }
    var assigned = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &assigned) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(fd, $0, &length)
      }
    }
    descriptor = fd
    port = UInt16(bigEndian: assigned.sin_port)
  }

  deinit { close() }

  /// The next connection, within `timeout` seconds.
  func accept(timeout: TimeInterval = 5) -> RawPeer? {
    var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
    guard poll(&poller, 1, Int32(timeout * 1000)) > 0 else { return nil }
    let accepted = Darwin.accept(descriptor, nil, nil)
    return accepted >= 0 ? RawPeer(accepted: accepted) : nil
  }

  func close() {
    guard descriptor >= 0 else { return }
    Darwin.close(descriptor)
    descriptor = -1
  }
}
