/// What the person chose about bridges (`docs/protocols/whistles.md`, "Transport: one socket over
/// Tor per whistle"): nyx-android's `TorBridgeConfig`. Nyx connects to Tor directly and moves to a
/// bridge by itself when Tor is blocked. `webtunnelLines` is the text of optional webtunnel bridge
/// lines, one per row; saved lines take Snowflake's place. It prints and reflects a count: a bridge
/// address is something to keep out of a log line.
public struct TorBridgeConfig: Sendable, Hashable, CustomStringConvertible, CustomReflectable {
  public let webtunnelLines: String

  public init(webtunnelLines: String = "") {
    self.webtunnelLines = webtunnelLines
  }

  /// How many bridge lines the text holds, blank rows not counted.
  public var lineCount: Int {
    webtunnelLines.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
      .count
  }

  public var description: String { "TorBridgeConfig(lines=\(lineCount))" }

  public var customMirror: Mirror {
    Mirror(self, children: ["lines": lineCount])
  }
}

/// The saved bridge lines cannot be read by this build: the person must replace or remove them.
public struct UnreadableTorBridgesError: Error, Sendable, Equatable {
  public init() {}
}

/// The text is not a list of webtunnel bridge lines. No message: it would hold the lines.
public struct InvalidTorBridgesError: Error, Sendable, Equatable, CustomStringConvertible {
  public init() {}

  public var description: String { "The bridge lines are not webtunnel lines" }
}
