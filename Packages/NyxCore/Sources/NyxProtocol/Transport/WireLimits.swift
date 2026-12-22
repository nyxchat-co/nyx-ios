import Foundation
import NyxFoundation

/// The limits the app's outgoing DIDComm plaintext keeps to (`docs/protocols/whistles.md`,
/// "Transport: one socket over Tor per whistle").
///
/// Message ids follow the protocol rule of 1–128 printable ASCII characters. Every id the app mints
/// is a UUID v4 string in lower case (`newID()`), which sits inside that rule.
public enum WireLimits {
  /// `text` with every U+0000 removed and every other character kept exactly as written.
  ///
  /// The organisation gateway stores text as Postgres `TEXT`, which holds every code point except
  /// U+0000. It ACKs and drops, with no receipt, a `whistle-open` or a basic message whose text
  /// carries one, and applies a close whose note carries one without the note. U+0000
  /// shows nothing a reader could see, so removing it before packing is what lets the message
  /// arrive at all. The text the organisation gateway stores (`whistle-open` text and
  /// basic-message bodies) goes through here.
  ///
  /// Returns `text` itself when it holds no U+0000.
  public static func withoutNul(_ text: String) -> String {
    guard text.utf8.contains(0) else { return text }
    var kept = String.UnicodeScalarView()
    kept.append(contentsOf: text.unicodeScalars.lazy.filter { $0 != "\0" })
    return String(kept)
  }

  /// A new message id: a random UUID v4 in lower case, as Java's `UUID.toString()` writes it
  /// (`Foundation.UUID.uuidString` is upper case).
  public static func newID() -> String {
    UUID().uuidString.lowercased()
  }
}

/// A frame was refused before the socket write because it is over the app's frame budget
/// (`AppConstants.WebSocket.maxFrameBytes`, `docs/protocols/attachments.md`, "Limits"): the port of
/// nyx-android's `domain/websocket/model/FrameTooLargeException.kt`. Nothing of it was written, and
/// the socket stays connected, so the next frame still goes out.
///
/// An error of its own rather than an `AppError`, so a caller can tell it from a lost connection
/// or invalid input; the caller that shows it reads it as "Message is too long".
///
/// The message holds the two sizes only, as callers log the error and a frame names its recipient
/// and carries a message. Their digits are grouped (`786,433`) because the log sanitiser redacts a
/// bare six-digit number as a PIN.
public struct FrameTooLargeError: Error, Sendable, Equatable, CustomStringConvertible {
  /// The frame's size in UTF-8 bytes, the size the socket would have written.
  public let frameBytes: Int64

  /// The budget it is over.
  public let limitBytes: Int64

  public init(frameBytes: Int64, limitBytes: Int64) {
    self.frameBytes = frameBytes
    self.limitBytes = limitBytes
  }

  /// `Frame of 786,433 bytes is over the 786,432-byte budget`.
  public var message: String {
    "Frame of \(Self.grouped(frameBytes)) bytes is over the \(Self.grouped(limitBytes))-byte budget"
  }

  public var description: String { message }

  /// `value` with its digits in groups of three, as Java's `%,d` writes it in `Locale.ROOT`.
  private static func grouped(_ value: Int64) -> String {
    let digits = Array(String(value.magnitude))
    var text = value < 0 ? "-" : ""
    for (index, digit) in digits.enumerated() {
      if index > 0 && (digits.count - index) % 3 == 0 { text.append(",") }
      text.append(digit)
    }
    return text
  }
}

/// The app's frame budget, held before every socket write: nyx-android's
/// `WebSocketManager.checkFrameBudget`.
public enum FrameBudget {
  private static let log = NyxLog(.websocket)

  /// Throws `FrameTooLargeError` when `frame` is over `limitBytes` in UTF-8 bytes, and logs the two
  /// sizes.
  public static func check(
    _ frame: String,
    limitBytes: Int = AppConstants.WebSocket.maxFrameBytes
  ) throws(FrameTooLargeError) {
    let frameBytes = Int64(frame.utf8.count)
    guard frameBytes > Int64(limitBytes) else { return }
    let refused = FrameTooLargeError(frameBytes: frameBytes, limitBytes: Int64(limitBytes))
    log.error("Not sent: \(refused.message)")
    throw refused
  }
}
