import Foundation

/// The issuer's clearnet origin the build names (`PAY_ISSUER_URL`, `Info.plist` key
/// `NyxPayIssuerURL`): a bare `https` origin, so a path or a query in the setting never reaches a
/// request.
public enum PayIssuerOrigin {
  public static let infoKey = "NyxPayIssuerURL"
  public static let codeEntryKey = "NyxPayCodeEntry"

  /// The origin of `value`, nil for a blank or unexpanded setting or anything but a plain https
  /// origin.
  public static func checked(_ value: String?) -> String? {
    guard let value, !value.contains("$("),
      let components = URLComponents(string: value.trimmingCharacters(in: .whitespaces)),
      components.scheme == "https", let host = components.host, !host.isEmpty,
      components.user == nil, components.query == nil, components.fragment == nil,
      components.path.isEmpty || components.path == "/"
    else { return nil }
    return "https://" + host + (components.port.map { ":\($0)" } ?? "")
  }

  /// Whether this build lets a person type an activation code (`PAY_CODE_ENTRY`, `Info.plist` key
  /// `NyxPayCodeEntry`): the App Store build does not.
  public static func codeEntry(info: [String: Any]?) -> Bool {
    (info?[codeEntryKey] as? String) == "YES"
  }

  public static func from(info: [String: Any]?) -> String? {
    checked(info?[infoKey] as? String)
  }
}
