import Foundation
import Testing

@testable import NyxTor

/// `NaviaPTBridgeTransports` over the real go-pt build. A webtunnel transport only listens on
/// loopback until a bridge dials it; nothing leaves the machine. go-pt keeps its state per process,
/// so the tests of this suite run one at a time and each ends with `stopAll`.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct BridgeTransportsTests {
  @Test("a transport name that is not snowflake or webtunnel is refused")
  func unsupported() async {
    let transports = NaviaPTBridgeTransports()

    for name in ["obfs4", "meek_lite", "", "Snowflake"] {
      do {
        _ = try await transports.start(name)
        Issue.record("\(name) started")
      } catch let error as BridgeTransportError {
        #expect(error.code == "unsupported_transport")
      } catch {
        Issue.record("another error")
      }
    }
  }

  @Test(
    "webtunnel listens on a loopback port, asking again gives the same port, and stopAll closes it")
  func webtunnelStartStop() async throws {
    let transports = NaviaPTBridgeTransports()
    await transports.stopAll()

    let port = try await transports.start("webtunnel")
    let again = try await transports.start("webtunnel")
    #expect(port != 0)
    #expect(again == port)
    #expect(try canConnect(to: port), "nothing listens on the port")

    await transports.stopAll()

    #expect(try !canConnect(to: port), "the port is still open")
  }

  @Test("a transport that was never started, runs, or was stopped has not failed")
  func notFailed() async throws {
    let transports = NaviaPTBridgeTransports()
    await transports.stopAll()
    #expect(await !transports.hasFailed("webtunnel"))
    #expect(await !transports.hasFailed("snowflake"))

    _ = try await transports.start("webtunnel")
    #expect(await !transports.hasFailed("webtunnel"))

    await transports.stopAll()
    #expect(await !transports.hasFailed("webtunnel"))
    #expect(await !transports.hasFailed("obfs4"), "a name go-pt does not know")
  }

  private func canConnect(to port: UInt16) throws -> Bool {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    return result == 0
  }
}
