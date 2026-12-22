/// The only SDP edits of the call design (`docs/protocols/calls.md`, "Media"): drop every candidate
/// that is not a relay candidate and blank the related address of the ones that are, on the way out
/// and on the way in. The related address of a relay candidate is the device's public mapped
/// address, so blanking it must not depend on what libwebrtc sanitises.
public enum SdpRelayFilter {
  /// `sdp` with every `a=candidate:` line whose type is not `relay` removed, and the related
  /// address of each relay candidate blanked. Every other line is kept as it was, with its line
  /// ending.
  public static func filter(_ sdp: String) -> Filtered {
    var kept = String()
    kept.reserveCapacity(sdp.utf8.count)
    var removed = 0
    var relay = 0
    for line in sdp.splitLinesKeepingEndings() {
      if line.text.hasPrefix("a=candidate:") {
        guard candidateType(of: line.text) == "relay" else {
          removed += 1
          continue
        }
        relay += 1
        kept += blankRelated(in: line.text)
        kept += line.ending
      } else {
        kept += line.text
        kept += line.ending
      }
    }
    return Filtered(sdp: kept, removedCandidates: removed, relayCandidates: relay)
  }

  /// The result of `filter(_:)`.
  public struct Filtered: Sendable, Equatable {
    public let sdp: String
    /// How many non-relay candidate lines were removed: finding one in what the app itself
    /// produced is a bug.
    public let removedCandidates: Int
    public let relayCandidates: Int
  }

  /// `candidate` (the text of one candidate, with or without `a=`) when it is a relay candidate,
  /// with its related address blanked; nil for any other type.
  public static func relayCandidate(_ candidate: String) -> String? {
    guard candidateType(of: candidate) == "relay" else { return nil }
    return blankRelated(in: candidate)
  }

  /// The token after `typ` in a candidate line, or nil.
  public static func candidateType(of candidate: String) -> String? {
    let tokens = candidate.split(separator: " ", omittingEmptySubsequences: true)
    guard let index = tokens.firstIndex(of: "typ"), index + 1 < tokens.count else { return nil }
    return String(tokens[index + 1])
  }

  /// The address and port of a candidate, tokens 5 and 6 of `candidate:<foundation> <component>
  /// <protocol> <priority> <address> <port> typ ...`.
  public static func address(of candidate: String) -> String? {
    var tokens = candidate.split(separator: " ", omittingEmptySubsequences: true)
    guard tokens.count > 5 else { return nil }
    tokens = Array(tokens[4...5])
    return "\(tokens[0]):\(tokens[1])"
  }

  /// The `ufrag` a candidate line names after the `ufrag` keyword, or nil.
  public static func ufrag(of candidate: String) -> String? {
    let tokens = candidate.split(separator: " ", omittingEmptySubsequences: true)
    guard let index = tokens.firstIndex(of: "ufrag"), index + 1 < tokens.count else { return nil }
    return String(tokens[index + 1])
  }

  /// The `a=ice-ufrag` of an SDP: the first one, or nil.
  public static func iceUfrag(of sdp: String) -> String? {
    for line in sdp.splitLinesKeepingEndings() where line.text.hasPrefix("a=ice-ufrag:") {
      return String(line.text.dropFirst("a=ice-ufrag:".count))
    }
    return nil
  }

  private static func blankRelated(in candidate: String) -> String {
    var tokens = candidate.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
    guard let rIndex = tokens.firstIndex(of: "raddr") else { return candidate }
    if rIndex + 1 < tokens.count { tokens[rIndex + 1] = "0.0.0.0" }
    if let pIndex = tokens.firstIndex(of: "rport"), pIndex + 1 < tokens.count {
      tokens[pIndex + 1] = "0"
    }
    return tokens.joined(separator: " ")
  }
}

extension String {
  struct SdpLine {
    let text: String
    let ending: String
  }

  /// The lines of `self`, each with its own `\r\n` or `\n` ending (none for an unterminated last
  /// line).
  fileprivate func splitLinesKeepingEndings() -> [SdpLine] {
    var lines: [SdpLine] = []
    var current = String.UnicodeScalarView()
    var iterator = unicodeScalars.makeIterator()
    var pendingCR = false
    while let scalar = iterator.next() {
      if scalar == "\n" {
        lines.append(SdpLine(text: String(current), ending: pendingCR ? "\r\n" : "\n"))
        current = String.UnicodeScalarView()
        pendingCR = false
        continue
      }
      if pendingCR {
        current.append("\r")
        pendingCR = false
      }
      if scalar == "\r" {
        pendingCR = true
      } else {
        current.append(scalar)
      }
    }
    if pendingCR { current.append("\r") }
    if !current.isEmpty { lines.append(SdpLine(text: String(current), ending: "")) }
    return lines
  }
}
