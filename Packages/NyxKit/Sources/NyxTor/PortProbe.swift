import Darwin
import Dispatch
import Foundation

/// Whether something still accepts connections on a loopback port. `TorController.start` asks it
/// of the SOCKS5 ports it handed out: iOS can reclaim the sockets of a suspended app, and
/// navia-tor's accept loop keeps retrying on a dead socket, so its listener still looks alive
/// while nothing answers on its port.
protocol PortProbe: Sendable {
  /// False when the connection to `127.0.0.1:port` is refused or cannot be made; true when it is
  /// made, and when it is still pending after a second (a listener that is alive and busy).
  func accepts(_ port: UInt16) async -> Bool
}

/// `PortProbe` over a plain TCP connect on a queue of its own, closed at once. Nothing is sent, so
/// navia-tor sees a connection that ends before its handshake, which it drops.
struct LoopbackPortProbe: PortProbe {
  private static let queue = DispatchQueue(
    label: "com.nyx.nyxchat.tor.probe", qos: .userInitiated, attributes: .concurrent)
  private static let timeoutMilliseconds: Int32 = 1000

  func accepts(_ port: UInt16) async -> Bool {
    await withCheckedContinuation { continuation in
      Self.queue.async { continuation.resume(returning: Self.connects(to: port)) }
    }
  }

  private static func connects(to port: UInt16) -> Bool {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return true }
    defer { close(descriptor) }
    let flags = fcntl(descriptor, F_GETFL)
    guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) >= 0 else { return true }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    if result == 0 { return true }
    guard errno == EINPROGRESS else { return false }
    var waiting = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
    guard poll(&waiting, 1, timeoutMilliseconds) > 0 else { return true }
    var failure: Int32 = 0
    var length = socklen_t(MemoryLayout<Int32>.size)
    guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &failure, &length) == 0 else { return true }
    return failure == 0
  }
}
