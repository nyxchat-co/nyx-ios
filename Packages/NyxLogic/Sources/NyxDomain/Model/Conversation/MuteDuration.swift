/// How long a mute lasts, as the mute sheet offers it.
public enum MuteDuration: CaseIterable, Sendable, Hashable {
  case hour
  case eightHours
  case day
  case week
  case always

  /// The `mutedUntil` of a mute started at `now`, in milliseconds since 1970.
  public func until(from now: Int64) -> Int64 {
    let hour: Int64 = 60 * 60 * 1_000
    switch self {
    case .hour: return now + hour
    case .eightHours: return now + 8 * hour
    case .day: return now + 24 * hour
    case .week: return now + 7 * 24 * hour
    case .always: return .max
    }
  }
}
