import NyxFoundation

/// What the app accepts as a PIN: exactly six ASCII digits.
public enum PinPolicy {
  /// The number of digits in a PIN.
  public static let length = AppConstants.Security.pinLength

  public static func isValid(_ pin: String) -> Bool {
    let units = pin.utf16
    return units.count == length && units.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
  }
}
