/// Thrown by `KeyGate.requireOpen(_:)` when a key is asked for while the gate is closed: the port
/// of nyx-android's `KeyGateClosedException`. It carries the `site` that asked and nothing else, in
/// debug and release builds alike, and describes itself by its message, so a log line that writes
/// it names the site only.
public struct KeyGateClosedError: Error, Sendable, Hashable, CustomStringConvertible {
  /// Where the key was asked for.
  public let site: KeyGate.Site

  public init(site: KeyGate.Site) {
    self.site = site
  }

  /// `Key gate closed: <site>`, the Android exception's message.
  public var message: String { "Key gate closed: \(site.rawValue)" }

  public var description: String { message }
}
