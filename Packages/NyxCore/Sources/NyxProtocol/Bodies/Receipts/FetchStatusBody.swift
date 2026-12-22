/// What the organisation's gateway reported about fetching an item a source sent (`fetch-status`,
/// `docs/protocols/attachments.md`, "`delivered` and `fetch-status`"): nyx-android's
/// `PeerFetchState` without `NONE`, which is no report.
public enum FetchStatus: String, Sendable, CaseIterable {
  /// The gateway downloaded and stored the item; the source deletes its blob.
  case fetched
  /// The blob was gone before the gateway fetched it.
  case expired
  /// The gateway's download failed verification.
  case corrupt
  /// The gateway did not accept the item.
  case refused
}

/// The body of a `navia-media/1.0/fetch-status` (`docs/protocols/attachments.md`, "`delivered` and
/// `fetch-status`"), a whistle gateway to the source, as nyx-android's `IncomingFetchStatusHandler`
/// reads it. The app never sends one.
public struct FetchStatusBody: Sendable, Equatable {
  /// A descriptor has at most ten items, so no index past 9 names one.
  public static let maxItems = 10

  /// The id of the descriptor message the report is about.
  public var messageId: String
  /// The status of each item index the entries name.
  public var statuses: [Int: FetchStatus]

  public init(messageId: String, statuses: [Int: FetchStatus]) {
    self.messageId = messageId
    self.statuses = statuses
  }

  /// The report `body` carries, or nil when it is not an object, its `message` is not a string
  /// that passes the protocol id rule, or its `items` is not an array.
  ///
  /// Each entry of `items` names one item: an entry that is not an object, whose `index` is not a
  /// JSON integer from 0 to 9, or whose `status` is not one of the four, is ignored, and the first
  /// entry for an index wins. `statuses` may be empty, and the handler then applies nothing.
  public static func decode(_ body: JSONValue?) -> FetchStatusBody? {
    guard let body = body?.objectValue,
      let messageId = body["message"]?.stringValue, MessageIdRule.isValid(messageId),
      let entries = body["items"]?.arrayValue
    else { return nil }
    var statuses: [Int: FetchStatus] = [:]
    for entry in entries {
      guard let entry = entry?.objectValue,
        let index = entry["index"]?.integerValue, (0..<Int64(maxItems)).contains(index),
        let status = entry["status"]?.stringValue.flatMap(FetchStatus.init(rawValue:))
      else { continue }
      if statuses[Int(index)] == nil { statuses[Int(index)] = status }
    }
    return FetchStatusBody(messageId: messageId, statuses: statuses)
  }
}
