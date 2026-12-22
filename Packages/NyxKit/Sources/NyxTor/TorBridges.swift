import Foundation
import NyxProtocol

/// How the Tor client reaches the network: directly, or through a bridge. Only Snowflake and
/// webtunnel exist. obfs4 and meek come from Lyrebird, which carries GPL-3.0 files, so Nyx ships
/// neither. Both transports are our own gomobile build (`NaviaPT`), which
/// `BridgeTransports` runs in this process; navia-tor reaches each on a loopback SOCKS5 port as an
/// unmanaged transport.
public enum TorBridgeSetting: Sendable, Equatable, CustomStringConvertible {
  /// Straight to the Tor network.
  case none

  /// Snowflake with the built-in bridge lines: no setup, for places where Tor is blocked.
  case snowflake

  /// The webtunnel bridge lines the user pasted or scanned. Make them with `Webtunnel.parse`.
  case webtunnel(Webtunnel)

  /// `description` names a count: a bridge address is something to keep out of a log line.
  public var description: String {
    switch self {
    case .none: "none"
    case .snowflake: "snowflake"
    case .webtunnel(let bridges): "webtunnel(lines=\(bridges.lines.count))"
    }
  }

  /// Webtunnel bridge lines that passed `parse`.
  public struct Webtunnel: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public static let maxLines = 32
    public static let maxLineLength = 4096

    /// The lines, trimmed, in the order given.
    public let lines: [String]

    private init(lines: [String]) {
      self.lines = lines
    }

    public var description: String { "Webtunnel(lines=\(lines.count))" }

    public var customMirror: Mirror { Mirror(self, children: ["lines": lines.count]) }

    private static let transport = "webtunnel"

    /// `$`-optional 40 hex digits: a relay's RSA identity.
    private static func isRsaIdentity(_ token: String) -> Bool {
      let digits = token.utf8.first == UInt8(ascii: "$") ? token.utf8.dropFirst() : token.utf8[...]
      return digits.count == 40 && digits.allSatisfy { $0.isASCIIHexDigit }
    }

    /// 43 base64 characters, no padding: a relay's Ed25519 identity.
    private static func isEd25519Identity(_ token: String) -> Bool {
      token.utf8.count == 43
        && token.utf8.allSatisfy {
          $0.isASCIILetterOrDigit || $0 == UInt8(ascii: "+") || $0 == UInt8(ascii: "/")
        }
    }

    /// One bridge line per text line. A line is `[Bridge] webtunnel <addr:port> <fingerprint>
    /// [k=v ...]`; blank lines are skipped. This keeps out what navia-tor would refuse anyway
    /// (another transport, control characters, a size over its limits, no `host:port`, no RSA
    /// fingerprint) so that a line that is saved is a line the client starts with. It follows the
    /// shape Arti's bridge parser asks for, not its every rule.
    ///
    /// Lines end at `\n`, `\r` or `\r\n`, as Kotlin's `lineSequence()` ends them: a Unicode line
    /// separator stays in its line, and is refused there as a character outside printable ASCII.
    ///
    /// - Throws: `InvalidBridgeLineError` for a line of another transport or one that is not a
    ///   complete bridge line, and when there is no line at all.
    public static func parse(_ text: String) throws -> Webtunnel {
      let lines = text.utf8.split(whereSeparator: { $0 == 0x0A || $0 == 0x0D })
        .map { AndroidText.trim(String(decoding: $0, as: UTF8.self)) }
        .filter { !$0.isEmpty }
      if lines.isEmpty || lines.count > maxLines { throw InvalidBridgeLineError() }
      for line in lines {
        if line.utf16.count > maxLineLength
          || line.unicodeScalars.contains(where: { !isPrintable($0) })
        {
          throw InvalidBridgeLineError()
        }
        let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let first = tokens.first else { throw InvalidBridgeLineError() }
        let skipBridgeWord = AndroidText.lowercase(first) == "bridge" ? 1 : 0
        guard tokens.count > skipBridgeWord, tokens[skipBridgeWord] == transport,
          isComplete(Array(tokens.dropFirst(skipBridgeWord + 1)))
        else { throw InvalidBridgeLineError() }
      }
      return Webtunnel(lines: lines)
    }

    private static func isPrintable(_ scalar: Unicode.Scalar) -> Bool {
      (0x20...0x7E).contains(scalar.value)
    }

    /// What follows the transport name: `host:port`, identities (one RSA at least, one Ed25519 at
    /// most), then `k=v` settings.
    private static func isComplete(_ rest: [String]) -> Bool {
      guard let hostPort = rest.first, isHostPort(hostPort) else { return false }
      let tail = Array(rest.dropFirst())
      let settingsFrom = tail.firstIndex { $0.contains("=") } ?? tail.count
      var rsa = 0
      var ed25519 = 0
      for token in tail.prefix(settingsFrom) {
        if isRsaIdentity(token) {
          rsa += 1
        } else if isEd25519Identity(token) {
          ed25519 += 1
        } else {
          return false
        }
      }
      return rsa == 1 && ed25519 <= 1 && tail.dropFirst(settingsFrom).allSatisfy(isSetting)
    }

    /// `k=v`: an `=` that is not the first character.
    private static func isSetting(_ token: String) -> Bool {
      guard let equals = token.firstIndex(of: "=") else { return false }
      return equals > token.startIndex
    }

    private static func isHostPort(_ token: String) -> Bool {
      guard let colon = token.lastIndex(of: ":"), colon > token.startIndex else { return false }
      let host = token[..<colon]
      let bracketed = host.hasPrefix("[") && host.hasSuffix("]") && host.count > 2
      if !bracketed && (host.contains("[") || host.contains("]")) { return false }
      guard let port = Int(token[token.index(after: colon)...]) else { return false }
      return (1...65535).contains(port)
    }
  }
}

/// What the person chose about bridges: optional webtunnel lines. The controller turns it into the
/// route a session runs (`TorBridgeSetting`).
public struct TorBridgeChoice: Sendable, Equatable, CustomStringConvertible {
  /// Saved webtunnel lines, which take Snowflake's place in the ladder.
  public let webtunnel: TorBridgeSetting.Webtunnel?

  public init(webtunnel: TorBridgeSetting.Webtunnel? = nil) {
    self.webtunnel = webtunnel
  }

  /// The bridge the ladder uses: the saved lines, else Snowflake.
  public var bridge: TorBridgeSetting { webtunnel.map { .webtunnel($0) } ?? .snowflake }

  public var description: String {
    "TorBridgeChoice(lines=\(webtunnel?.lines.count ?? 0))"
  }
}

/// "Direct was blocked and a bridge worked", and when direct last failed. No identifier of a
/// network: it adds nothing an examiner of the phone does not have in Arti's own state.
public struct TorBridgeMemory: Sendable, Equatable, Codable {
  /// Milliseconds since the epoch when direct was last judged blocked.
  public let blockedAt: Int64

  public init(blockedAt: Int64) {
    self.blockedAt = blockedAt
  }
}

/// Where the controller keeps the `TorBridgeMemory`. It must work before the first unlock, so the
/// app backs it with the wake store; reads and writes never throw: a memory that cannot be written
/// only means the next session tries direct first.
public protocol TorBridgeMemoryStore: Sendable {
  func read() -> TorBridgeMemory?
  func write(_ memory: TorBridgeMemory?)
}

/// A pasted bridge line is not a webtunnel line. No message: it would hold the line.
public struct InvalidBridgeLineError: Error, Sendable, Equatable, CustomStringConvertible {
  public var description: String { "The bridge line is not a webtunnel line" }
}

/// What a `TorBridgeSetting` means for the client: the lines for `TorStartConfig.bridgeLines` and
/// the transports whose listeners must run before it starts, one `BridgeEndpoint` each. No
/// transport is needed when the lines are empty.
struct TorBridgePlan: Equatable, CustomStringConvertible {
  static let snowflake = "snowflake"
  static let webtunnel = "webtunnel"

  let bridgeLines: [String]
  let transports: [String]

  static func of(_ setting: TorBridgeSetting, builtinSnowflakeLines: () throws -> [String]) rethrows
    -> TorBridgePlan
  {
    switch setting {
    case .none: TorBridgePlan(bridgeLines: [], transports: [])
    case .snowflake:
      TorBridgePlan(bridgeLines: try builtinSnowflakeLines(), transports: [snowflake])
    case .webtunnel(let bridges): TorBridgePlan(bridgeLines: bridges.lines, transports: [webtunnel])
    }
  }

  var description: String {
    "TorBridgePlan(bridgeLines=\(bridgeLines.count), transports=\(transports))"
  }
}

extension UInt8 {
  fileprivate var isASCIIHexDigit: Bool {
    (0x30...0x39).contains(self) || (0x41...0x46).contains(self) || (0x61...0x66).contains(self)
  }

  fileprivate var isASCIILetterOrDigit: Bool {
    (0x30...0x39).contains(self) || (0x41...0x5A).contains(self) || (0x61...0x7A).contains(self)
  }
}
