/// The `fund` control frame and its `funded` reply (`docs/protocols/pay.md`, "Fund"): the body the
/// app sends and the words it reads back. Nothing here holds a token or a DID past the call; the
/// caller owns both.
public enum PayFundCodec {
  public static let typeFund = "https://didcomm.org/navia/1.0/fund"
  public static let typeFunded = "https://didcomm.org/navia/1.0/funded"

  /// The most items one `fund` frame carries by default; the mediator refuses more.
  public static let maxItems = 64

  /// What the mediator did with one item.
  public enum Answer: String, Sendable, Equatable, CaseIterable {
    /// The mark was set and the token is burnt.
    case ok
    /// The DID already carries this kind of mark; the token is not burnt.
    case already
    /// The token was spent before: burnt, but no mark of this item.
    case spent
    /// Not a token of a listed key, not signed, or of another challenge; not burnt.
    case invalid
    /// The DID is not one the mediator holds; not burnt.
    case gone
  }

  /// One item of the frame: the DID, the kind of mark (`in` or `ring`) and the token written in
  /// unpadded base64url.
  public struct Item: Sendable, Equatable {
    public let did: String
    public let kind: String
    public let token: String

    public init(did: String, kind: String, token: String) {
      self.did = did
      self.kind = kind
      self.token = token
    }
  }

  /// The members of the frame for `items`, or nil when there are none or more than `maxItems`. The
  /// control client adds `session`.
  public static func members(items: [Item]) -> JSONObject? {
    guard (1...maxItems).contains(items.count) else { return nil }
    var array = JSONArray()
    for item in items {
      var object = JSONObject()
      object.put("did", item.did)
      object.put("kind", item.kind)
      object.put("token", item.token)
      array.put(.object(object))
    }
    var members = JSONObject()
    members.put("items", array)
    return members
  }

  /// The words of a `funded` reply, one for each of `count` items, in order; nil when the body is
  /// not that: not JSON, no `results`, another length, or a word the contract does not define.
  public static func answers(of body: String, count: Int) -> [Answer]? {
    guard let object = try? JSONObject(parsing: body), let results = object.optJSONArray("results"),
      results.count == count
    else { return nil }
    var answers: [Answer] = []
    for index in 0..<results.count {
      guard case .string(let word)? = results.opt(index), let answer = Answer(rawValue: word)
      else { return nil }
      answers.append(answer)
    }
    return answers
  }
}
