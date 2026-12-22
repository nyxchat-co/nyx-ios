import Darwin
import Foundation
import Testing

@testable import NyxTor

/// `LoopbackPortProbe` over real loopback sockets: a listener answers, a closed port refuses.
@Suite(.timeLimit(.minutes(1)))
struct PortProbeTests {
  @Test("a port with a listener accepts, and a port nobody listens on does not")
  func listenerAndRefusal() async throws {
    let listener = try Listener()
    let probe = LoopbackPortProbe()

    #expect(await probe.accepts(listener.port))

    let port = listener.port
    listener.close()
    #expect(await !probe.accepts(port), "a port that was closed still accepts")
  }

  /// A listening socket on 127.0.0.1 that never accepts.
  private final class Listener: @unchecked Sendable {
    private var descriptor: Int32
    let port: UInt16

    init() throws {
      let fd = socket(AF_INET, SOCK_STREAM, 0)
      guard fd >= 0 else { throw POSIXError(.EIO) }
      var address = sockaddr_in()
      address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      address.sin_family = sa_family_t(AF_INET)
      address.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
      let bound = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
      }
      var length = socklen_t(MemoryLayout<sockaddr_in>.size)
      let named = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
      }
      guard bound == 0, named == 0, listen(fd, 8) == 0 else {
        Darwin.close(fd)
        throw POSIXError(.EADDRNOTAVAIL)
      }
      descriptor = fd
      port = UInt16(bigEndian: address.sin_port)
    }

    func close() {
      guard descriptor >= 0 else { return }
      Darwin.close(descriptor)
      descriptor = -1
    }

    deinit { close() }
  }
}
