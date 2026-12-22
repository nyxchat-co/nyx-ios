import Dispatch
import Foundation
import NaviaPT

/// The pluggable transports that navia-tor's bridges need, running in this process behind a
/// loopback SOCKS5 port each: Snowflake and webtunnel only. The port of nyx-android's
/// `BridgeTransports`.
protocol BridgeTransports: Sendable {
  /// Starts `transport` (`snowflake` or `webtunnel`) and returns its port. A transport that
  /// already runs returns the port it has.
  ///
  /// - Throws: `BridgeTransportError` when it does not start.
  func start(_ transport: String) async throws -> UInt16

  /// Whether `transport`'s listener died without a stop: the OS closed its socket, which iOS can
  /// do to a suspended app. A transport that was never started, or was stopped, has not failed.
  /// `stopAll` clears the failure, and a start after it gives a new port.
  func hasFailed(_ transport: String) async -> Bool

  /// Closes every transport and the connections through them. A restart gives new ports.
  func stopAll() async
}

/// A transport did not start. `code` is fixed text (`listen_failed`, `invalid_config`, ...), never a
/// bridge or an address.
struct BridgeTransportError: Error, Sendable, Equatable, CustomStringConvertible {
  let code: String

  var description: String { code }
}

/// `BridgeTransports` on `NaviaPT`, our own gomobile build of the Snowflake and webtunnel clients
/// (Snowflake v2.15.4, webtunnel v0.0.7; no Lyrebird, no IPtProxy). Nothing is logged by the
/// library unless a sink is set, and none is.
///
/// The calls block while a transport listens or closes (`Stop` waits up to two seconds), so they
/// run on a serial queue of their own, never on a thread of the cooperative pool. One queue also
/// keeps a start and a `stopAll` in the order they were asked.
final class NaviaPTBridgeTransports: BridgeTransports {
  static let codeUnsupported = "unsupported_transport"
  static let codeStartFailed = "pt_start_failed"

  private static let queue = DispatchQueue(
    label: "com.nyx.nyxchat.tor.transports", qos: .userInitiated)

  func start(_ transport: String) async throws -> UInt16 {
    try await withCheckedThrowingContinuation { continuation in
      Self.queue.async {
        continuation.resume(with: Result { try Self.startBlocking(transport) })
      }
    }
  }

  func hasFailed(_ transport: String) async -> Bool {
    await withCheckedContinuation { continuation in
      Self.queue.async {
        continuation.resume(returning: NaviaptState(transport) == NaviaptStateFailed)
      }
    }
  }

  func stopAll() async {
    await withCheckedContinuation { continuation in
      Self.queue.async {
        NaviaptStopAll()
        continuation.resume()
      }
    }
  }

  private static func startBlocking(_ transport: String) throws -> UInt16 {
    var port = 0
    var failure: NSError?
    let started: Bool
    switch transport {
    case TorBridgePlan.snowflake:
      started = NaviaptStartSnowflake(nil, &port, &failure)
    case TorBridgePlan.webtunnel:
      started = NaviaptStartWebtunnel(&port, &failure)
    default:
      throw BridgeTransportError(code: codeUnsupported)
    }
    guard started, failure == nil, let number = UInt16(exactly: port), number != 0 else {
      throw BridgeTransportError(code: lastErrorCode(of: transport))
    }
    return number
  }

  /// The code the library keeps for the transport's last failure (`listen_failed`,
  /// `invalid_config`, ...), or `pt_start_failed` when it holds none or holds anything that is not
  /// a code: the status carries this text, so it is never free text.
  private static func lastErrorCode(of transport: String) -> String {
    let code = NaviaptLastError(transport)
    let isCode =
      !code.isEmpty && code.utf8.count <= 32
      && code.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x5F }
    return isCode ? code : codeStartFailed
  }
}
