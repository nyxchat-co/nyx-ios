import Foundation
import NyxFoundation

/// What a linked device has been given: tokens of `epoch`, as one `tokens` sync item carries them
/// (navia's `docs/protocol.md`, 7.7).
public struct GivenTokens: Sendable, Equatable, CustomStringConvertible {
  public let epoch: String
  public let tokens: [Data]

  public init(epoch: String, tokens: [Data]) {
    self.epoch = epoch
    self.tokens = tokens
  }

  public var description: String { "GivenTokens(epoch=\(epoch), count=\(tokens.count))" }
}

/// The `tokens` item of the `sync` body: `{"t":"tokens","epoch":"YYYY-MM","tokens":[<base64url>]}`.
/// A token is bearer and carries only its month, so nothing in it names the device.
public enum TokenItems {
  /// Tokens one item carries: a token is a few hundred bytes, and a sync batch stays near 32 KiB.
  public static let perItem = 64

  private static let maxTokenBytes = 1024

  public static func items(epoch: String, tokens: [Data]) -> [SyncItem] {
    stride(from: 0, to: tokens.count, by: perItem).map { start in
      var array = JSONArray()
      for token in tokens[start..<min(start + perItem, tokens.count)] {
        array.put(.string(Base64Url.encode(token)))
      }
      var body = JSONObject()
      body.put("epoch", epoch)
      body.put("tokens", array)
      return .linking(.tokens, body)
    }
  }

  /// The tokens of `body`, or nil when it is not exactly an item of this kind.
  public static func parse(_ body: JSONObject) -> GivenTokens? {
    guard let epoch = body.optNonEmptyString("epoch"), isEpoch(epoch),
      let array = body.optJSONArray("tokens"), array.count > 0, array.count <= perItem
    else { return nil }
    var tokens: [Data] = []
    for index in 0..<array.count {
      guard case .string(let text)? = array.opt(index), let token = Base64Url.decode(text),
        !token.isEmpty, token.count <= maxTokenBytes
      else { return nil }
      tokens.append(token)
    }
    return GivenTokens(epoch: epoch, tokens: tokens)
  }

  private static func isEpoch(_ text: String) -> Bool {
    let parts = text.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0].count == 4, parts[1].count == 2,
      parts[0].allSatisfy(\.isASCII), parts[0].allSatisfy(\.isNumber),
      let month = Int(parts[1]), parts[1].allSatisfy(\.isNumber)
    else { return false }
    return (1...12).contains(month)
  }
}

/// How the main device splits the tokens it holds among the devices of the account, by what each
/// needs and not by a batch size.
public enum TokenShares {
  /// A device with no history of marks is still given this many, enough to answer the first chats.
  public static let minNeed = 64

  /// What each linked device should hold in all, out of `pool` tokens the main device has (those
  /// it holds and those it gave before). A device that needs less than its fair part gets its
  /// need; when the needs together exceed the pool, every device, the main one included, gets the
  /// same part of its need.
  public static func targets(pool: Int, mainNeed: Int, needs: [String: Int]) -> [String: Int] {
    let total = Int64(mainNeed) + needs.values.reduce(0) { $0 + Int64($1) }
    if total <= Int64(pool) { return needs }
    return needs.mapValues { Int(Int64(pool) * Int64($0) / total) }
  }

  public static func need(markedDids: Int) -> Int { max(markedDids, minNeed) }

  public static func delta(target: Int, given: Int, free: Int) -> Int {
    min(max(target - given, 0), free)
  }
}
