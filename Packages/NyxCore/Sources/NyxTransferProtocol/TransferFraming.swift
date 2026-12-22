/// Why a handshake frame could not be read.
public enum TransferFramingError: Error, Sendable, Equatable {
  /// The announced length is above the cap.
  case protocolViolation
  /// The bytes ended before the frame did.
  case peerClosed
}

/// Handshake framing: a 4 byte big-endian length, then that many bytes. The length is checked
/// against the cap before anything is read for it, so a peer cannot make a reader wait for or
/// allocate a payload the protocol never sends.
///
/// The port of nyx-android's `TransferFraming`, without its socket: the timeout of a read is the
/// reader's, and a frame read from bytes in memory ends where the bytes do.
public enum TransferFraming {
  /// Largest handshake frame: a key and a MAC are 32 bytes.
  public static let maxHandshakeFrame = 64

  /// The bytes of the length header.
  public static let headerSize = 4

  /// The frame of `payload`: its length, then the bytes.
  public static func frame(_ payload: [UInt8]) -> [UInt8] {
    let count = UInt32(truncatingIfNeeded: payload.count)
    return [UInt8(truncatingIfNeeded: count >> 24), UInt8(truncatingIfNeeded: count >> 16)]
      + [UInt8(truncatingIfNeeded: count >> 8), UInt8(truncatingIfNeeded: count)] + payload
  }

  /// The payload length `header` announces, when it is at most `maximum`.
  ///
  /// - Throws: `protocolViolation` for a longer one, a length of 2^31 or more included, which the
  ///   JVM reads as negative.
  public static func payloadLength(
    header: [UInt8], maximum: Int
  ) throws(TransferFramingError) -> Int {
    precondition(header.count == headerSize, "a frame header is four bytes")
    let length = header.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    guard length <= UInt64(maximum) else { throw .protocolViolation }
    return Int(length)
  }

  /// The payload of the first frame of `bytes`, which may be followed by more.
  ///
  /// - Throws: `peerClosed` when `bytes` ends inside the header or the payload, and
  ///   `protocolViolation` for a length above `maximum`, checked as soon as the header is whole.
  public static func read(
    _ bytes: [UInt8], maximum: Int = maxHandshakeFrame
  ) throws(TransferFramingError) -> [UInt8] {
    guard bytes.count >= headerSize else { throw .peerClosed }
    let length = try payloadLength(header: Array(bytes[..<headerSize]), maximum: maximum)
    guard bytes.count >= headerSize + length else { throw .peerClosed }
    return Array(bytes[headerSize..<(headerSize + length)])
  }
}
