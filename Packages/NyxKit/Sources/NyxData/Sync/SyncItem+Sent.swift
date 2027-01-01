import NyxProtocol

extension SyncItem {
  /// The chat and the inner message of a `sent` item.
  var sentParts: (conv: String, inner: JSONObject)? {
    if case .sent(let conv, let inner, _) = self { (conv, inner) } else { nil }
  }
}
