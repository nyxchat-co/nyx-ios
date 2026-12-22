import CryptoKit
import Foundation
import Network
import os

/// A WebSocket server on the loopback interface, for the tests of the app's real transport
/// (`URLSessionWebSocketTransport`): an `NWListener` on 127.0.0.1, on a port the system picks,
/// that speaks RFC 6455 itself over TCP.
///
/// It frames by hand rather than with `NWProtocolWebSocket`, which drops the frames still unread
/// when the client's close frame and FIN arrive together and reports the connection gone instead,
/// so a test could not tell what the client sent before its close. Frames are unfragmented, as
/// `URLSessionWebSocketTask` sends them.
///
/// It records every frame a client sends (`received`), answers a client's close frame with one of
/// the same code and then drops the connection, and answers pings only when made with
/// `answersPings`. `onConnect` runs on each connection once its upgrade is done, so a test can send
/// frames and a close from the mediator's side.
final class LoopbackWebSocketServer: Sendable {
  /// A frame a client sent.
  enum Received: Sendable, Equatable {
    case text(String)
    case ping
    case close(code: Int, reason: String)
  }

  /// One client's connection, as `onConnect` gets it.
  struct Peer: Sendable {
    fileprivate let connection: NWConnection
    /// The bytes read and not yet parsed, and whether the server sent its close frame.
    fileprivate let state = OSAllocatedUnfairLock(initialState: (buffer: Data(), sentClose: false))

    /// Sends `text` as a text frame.
    func send(_ text: String) {
      write(opcode: 0x1, payload: Data(text.utf8))
    }

    /// Sends a close frame with `code` and `reason`, after every frame sent before it.
    func close(code: UInt16, reason: String) {
      state.withLock { $0.sentClose = true }
      write(opcode: 0x8, payload: Self.closePayload(code: code, reason: reason))
    }

    /// Answers the client's close frame with one of `code`, then drops the connection.
    fileprivate func answerClose(code: UInt16) {
      write(opcode: 0x8, payload: Self.closePayload(code: code, reason: "")) {
        connection.cancel()
      }
    }

    /// Writes one unmasked, unfragmented frame, as a server sends it, then runs `then`.
    fileprivate func write(opcode: UInt8, payload: Data, then: (@Sendable () -> Void)? = nil) {
      var frame = Data([0x80 | opcode])
      switch payload.count {
      case ..<126:
        frame.append(UInt8(payload.count))
      case ...0xFFFF:
        frame.append(126)
        frame.append(Self.bigEndian(UInt16(payload.count)))
      default:
        frame.append(127)
        frame.append(Self.bigEndian(UInt64(payload.count)))
      }
      frame.append(payload)
      connection.send(content: frame, completion: .contentProcessed { _ in then?() })
    }

    private static func closePayload(code: UInt16, reason: String) -> Data {
      bigEndian(code) + Data(reason.utf8)
    }

    private static func bigEndian(_ value: some FixedWidthInteger) -> Data {
      withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
  }

  /// RFC 6455's key suffix for `Sec-WebSocket-Accept`.
  private static let acceptGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

  private let listener: NWListener
  private let queue = DispatchQueue(label: "com.nyx.nyxchat.tests.loopback-websocket")
  private let answersPings: Bool
  private let upgradeDate: String?
  private let onConnect: @Sendable (Peer) -> Void
  private let state = OSAllocatedUnfairLock(
    initialState: (
      received: [Received](), connections: [NWConnection](),
      waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)]()
    ))

  /// A server that answers pings when `answersPings`, and runs `onConnect` on each connection once
  /// its upgrade is done. The upgrade reply carries `Date: upgradeDate` when one is given.
  /// `start()` starts it.
  init(
    answersPings: Bool = true, upgradeDate: String? = nil,
    onConnect: @escaping @Sendable (Peer) -> Void = { _ in }
  ) throws {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
    self.answersPings = answersPings
    self.upgradeDate = upgradeDate
    self.onConnect = onConnect
  }

  /// The frames clients sent so far, oldest first.
  var received: [Received] { state.withLock { $0.received } }

  /// Returns once clients have sent `count` frames in all. It waits for the frames themselves, so
  /// the test's own time limit is its only bound.
  func waitForFrames(_ count: Int) async {
    await withCheckedContinuation { continuation in
      let ready = state.withLock { state in
        if state.received.count >= count { return true }
        state.waiters.append((count, continuation))
        return false
      }
      if ready { continuation.resume() }
    }
  }

  /// The text frames clients sent so far, oldest first.
  var receivedTexts: [String] {
    received.compactMap { frame in
      guard case .text(let text) = frame else { return nil }
      return text
    }
  }

  /// Starts listening.
  ///
  /// - Returns: the URL a client dials, `ws://127.0.0.1:<port>/ws`.
  func start() async throws -> URL {
    struct NoURL: Error {}
    let started = OSAllocatedUnfairLock(initialState: false)
    let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
      listener.stateUpdateHandler = { [listener] state in
        let result: Result<UInt16, any Error>? =
          switch state {
          case .ready: listener.port.map { .success($0.rawValue) }
          case .failed(let error): .failure(error)
          default: nil
          }
        guard let result else { return }
        let first = started.withLock { started in
          defer { started = true }
          return !started
        }
        if first { continuation.resume(with: result) }
      }
      listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
      listener.start(queue: queue)
    }
    guard let url = URL(string: "ws://127.0.0.1:\(port)/ws") else { throw NoURL() }
    return url
  }

  /// Stops listening and drops every connection.
  func stop() {
    listener.cancel()
    for connection in state.withLock({ $0.connections }) { connection.cancel() }
  }

  private func accept(_ connection: NWConnection) {
    state.withLock { $0.connections.append(connection) }
    let peer = Peer(connection: connection)
    connection.start(queue: queue)
    upgrade(peer)
  }

  /// Reads the client's upgrade request and answers it with `101 Switching Protocols`.
  private func upgrade(_ peer: Peer) {
    peer.connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
      [weak self] content, _, _, error in
      guard let self, error == nil, let content else { return }
      let buffered = peer.state.withLock { state in
        state.buffer.append(content)
        return state.buffer
      }
      guard let end = buffered.range(of: Data("\r\n\r\n".utf8)) else {
        self.upgrade(peer)
        return
      }
      peer.state.withLock { $0.buffer.removeSubrange(..<end.upperBound) }
      let request = String(decoding: buffered[..<end.lowerBound], as: UTF8.self)
      let header = "sec-websocket-key:"
      let key =
        request.split(separator: "\r\n")
        .first { $0.lowercased().hasPrefix(header) }
        .map { $0.dropFirst(header.count).trimmingCharacters(in: .whitespaces) } ?? ""
      let accept = Data(Insecure.SHA1.hash(data: Data((key + Self.acceptGUID).utf8)))
        .base64EncodedString()
      let response =
        "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
        + (upgradeDate.map { "Date: \($0)\r\n" } ?? "")
        + "Sec-WebSocket-Accept: \(accept)\r\n\r\n"
      peer.connection.send(
        content: Data(response.utf8),
        completion: .contentProcessed { [weak self] _ in
          guard let self else { return }
          self.onConnect(peer)
          if self.parseFrames(of: peer) { self.receiveFrames(of: peer) }
        })
    }
  }

  /// Reads `peer`'s bytes and records its frames, until its close frame or the end of its stream.
  private func receiveFrames(of peer: Peer) {
    peer.connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
      [weak self] content, _, isComplete, error in
      guard let self else { return }
      if let content { peer.state.withLock { $0.buffer.append(content) } }
      guard self.parseFrames(of: peer), error == nil, !isComplete else { return }
      self.receiveFrames(of: peer)
    }
  }

  /// Records every whole frame buffered for `peer`, and answers its pings and its close. False
  /// once its close frame was read.
  private func parseFrames(of peer: Peer) -> Bool {
    while let frame = peer.state.withLock({ Self.takeFrame(from: &$0.buffer) }) {
      let (opcode, payload) = frame
      switch opcode {
      case 0x1:
        record(.text(String(decoding: payload, as: UTF8.self)))
      case 0x8:
        // A close frame without a code reports 1005, RFC 6455's "no status received"
        let code = payload.count >= 2 ? Int(payload[0]) << 8 | Int(payload[1]) : 1_005
        record(.close(code: code, reason: String(decoding: payload.dropFirst(2), as: UTF8.self)))
        if peer.state.withLock({ $0.sentClose }) {
          peer.connection.cancel()
        } else {
          peer.answerClose(code: UInt16(clamping: code))
        }
        return false
      case 0x9:
        record(.ping)
        if answersPings { peer.write(opcode: 0xA, payload: payload) }
      default:
        break
      }
    }
    return true
  }

  /// The opcode and the unmasked payload of the first whole frame of `buffer`, which it removes;
  /// nil while no whole frame is buffered.
  private static func takeFrame(from buffer: inout Data) -> (UInt8, Data)? {
    let bytes = [UInt8](buffer)
    guard bytes.count >= 2 else { return nil }
    let opcode = bytes[0] & 0x0F
    let maskLength = bytes[1] & 0x80 != 0 ? 4 : 0
    var length = Int(bytes[1] & 0x7F)
    var offset = 2
    if length == 126 {
      guard bytes.count >= 4 else { return nil }
      length = Int(bytes[2]) << 8 | Int(bytes[3])
      offset = 4
    } else if length == 127 {
      guard bytes.count >= 10 else { return nil }
      length = bytes[2..<10].reduce(0) { $0 << 8 | Int($1) }
      offset = 10
    }
    guard bytes.count >= offset + maskLength + length else { return nil }
    let mask = bytes[offset..<(offset + maskLength)]
    offset += maskLength
    var payload = Array(bytes[offset..<(offset + length)])
    for index in payload.indices where maskLength > 0 {
      payload[index] ^= mask[mask.startIndex + index % 4]
    }
    buffer = Data(bytes[(offset + length)...])
    return (opcode, Data(payload))
  }

  private func record(_ frame: Received) {
    let ready = state.withLock { state in
      state.received.append(frame)
      let ready = state.waiters.filter { $0.count <= state.received.count }
      state.waiters.removeAll { $0.count <= state.received.count }
      return ready
    }
    for waiter in ready { waiter.continuation.resume() }
  }
}
