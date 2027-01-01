/// How long Nyx may go without an unlock before the presence check erases it: nyx-android's
/// `PresenceInterval`. Nothing shorter than a day, since sleep plus a dead battery must not erase a
/// phone, and no free-form entry, for the reason `AppLockTimeout` gives.
public enum PresenceInterval: Int64, Sendable, Hashable, CaseIterable, Codable {
  case hours24 = 86_400_000
  case days3 = 259_200_000
  case days7 = 604_800_000
  case days14 = 1_209_600_000
  case days30 = 2_592_000_000

  /// The interval in milliseconds, as it is stored.
  public var millis: Int64 { rawValue }

  /// What the picker starts on when the check is turned on.
  public static let defaultInterval = PresenceInterval.days7

  /// The rung of a stored value, or the shortest rung for anything else: a longer window must
  /// never come out of a value that is not one of ours.
  public static func fromMillisOrDefault(_ millis: Int64) -> PresenceInterval {
    PresenceInterval(rawValue: millis) ?? .hours24
  }
}

/// What the presence check keeps between runs. `usedMs` is the time counted against `intervalMs`
/// up to the anchor, the point of the last look at the clocks. `remindedStage` is the last reminder
/// handed to the system since the last confirmation.
public struct PresenceState: Sendable, Hashable, Codable {
  public var enabled: Bool
  public var intervalMs: Int64
  public var usedMs: Int64
  public var anchorElapsedMs: Int64
  public var anchorBoot: String?
  public var anchorWallMs: Int64
  public var remindedStage: Int

  public init(
    enabled: Bool, intervalMs: Int64, usedMs: Int64, anchorElapsedMs: Int64, anchorBoot: String?,
    anchorWallMs: Int64, remindedStage: Int
  ) {
    self.enabled = enabled
    self.intervalMs = intervalMs
    self.usedMs = usedMs
    self.anchorElapsedMs = anchorElapsedMs
    self.anchorBoot = anchorBoot
    self.anchorWallMs = anchorWallMs
    self.remindedStage = remindedStage
  }

  /// The interval a stored state is read with: a stored value that is not one of the rungs (a
  /// corrupt or planted record) is the shortest rung, so the policy always has its reminders to
  /// lead with and never a longer window than the owner chose.
  var effectiveIntervalMs: Int64 {
    PresenceInterval.fromMillisOrDefault(intervalMs).millis
  }

  /// The state with every field in the range the policy computes in: a record that was damaged or
  /// planted must not trap an overflow at start-up. A negative count or clock reads as zero.
  public func sanitized() -> PresenceState {
    var next = self
    next.usedMs = max(0, usedMs)
    next.anchorElapsedMs = max(0, anchorElapsedMs)
    next.anchorWallMs = max(0, anchorWallMs)
    next.remindedStage = min(max(0, remindedStage), 3)
    next.intervalMs = effectiveIntervalMs
    return next
  }

  /// The state of a check that is off.
  public static let off = PresenceState(
    enabled: false, intervalMs: PresenceInterval.defaultInterval.millis, usedMs: 0,
    anchorElapsedMs: 0, anchorBoot: nil, anchorWallMs: 0, remindedStage: 0)
}

/// The three clocks at one moment: milliseconds since boot, the boot's identity, and the wall
/// clock. A nil boot is a boot id the system did not give.
public struct PresenceNow: Sendable, Hashable {
  public var elapsedMs: Int64
  public var boot: String?
  public var wallMs: Int64

  public init(elapsedMs: Int64, boot: String?, wallMs: Int64) {
    self.elapsedMs = elapsedMs
    self.boot = boot
    self.wallMs = wallMs
  }
}

/// The presence check's rule, pure and the same as nyx-android's `PresencePolicy` (the cases of
/// `PresencePolicyTests` are the shared vector). The time without an unlock is counted on the
/// monotonic clock within one boot, and on the wall clock across a boot, which is the only witness
/// of the time the phone was off. The count only grows until `confirm` sets it back.
public enum PresencePolicy {
  static let hour: Int64 = 3_600_000

  /// The longest the next look at the clocks waits.
  public static let maxTick: Int64 = 6 * hour

  /// The longest it waits once the first reminder is out.
  public static let windowTick: Int64 = hour

  /// How long before the deadline each reminder goes, earliest first. The 24-hour rung has no
  /// 24-hour lead.
  public static func reminderLeads(intervalMs: Int64) -> [Int64] {
    [24 * hour, 6 * hour, hour].filter { $0 < intervalMs }
  }

  /// The state after a look at the clocks at `now`.
  ///
  /// Within one boot only the monotonic clock counts: a change of the date, forward or back, does
  /// nothing. A boot is new when its id differs, or when the monotonic clock is below the anchor
  /// (no boot id, or a reused one). Across a boot the wall clock counts the gap, but never past the
  /// first reminder: a clock set forward must not erase the phone by itself, so only monotonic time
  /// within a boot takes the count further, and the owner gets every reminder and the time after it
  /// to unlock. A wall clock behind the anchor is a gap nobody can know, and the count jumps to the
  /// first reminder. The count never goes down.
  public static func advance(_ state: PresenceState, now: PresenceNow) -> PresenceState {
    let interval = state.effectiveIntervalMs
    let sameBoot = now.boot == state.anchorBoot && now.elapsedMs >= state.anchorElapsedMs
    let firstStageStart = interval - (reminderLeads(intervalMs: interval).first ?? 0)
    let used: Int64
    if sameBoot {
      used = saturatingAdd(state.usedMs, now.elapsedMs - state.anchorElapsedMs)
    } else if now.wallMs >= state.anchorWallMs {
      let counted = saturatingAdd(state.usedMs, now.wallMs - state.anchorWallMs)
      used = min(counted, max(state.usedMs, firstStageStart))
    } else {
      // The clock is behind a moment it has seen: the owner gets the whole reminder window
      used = max(state.usedMs, firstStageStart)
    }
    var next = state
    next.intervalMs = interval
    next.usedMs = used
    next.anchorElapsedMs = now.elapsedMs
    next.anchorBoot = now.boot
    next.anchorWallMs = now.wallMs
    return next
  }

  public static func isDue(_ state: PresenceState) -> Bool {
    state.enabled && state.usedMs >= state.effectiveIntervalMs
  }

  /// How many reminders are out by now, 0 to 3.
  public static func stage(_ state: PresenceState) -> Int {
    let interval = state.effectiveIntervalMs
    return reminderLeads(intervalMs: interval).filter { state.usedMs >= interval - $0 }.count
  }

  /// How long until the next look at the clocks: the next reminder, the deadline, or the cap,
  /// whichever is first.
  public static func nextTickDelay(_ state: PresenceState) -> Int64 {
    let interval = state.effectiveIntervalMs
    let remaining = interval - state.usedMs
    if remaining <= 0 { return 0 }
    let ahead = reminderLeads(intervalMs: interval).map { interval - $0 - state.usedMs }
    let nextReminder: Int64 = ahead.filter { $0 > 0 }.min() ?? remaining
    let cap: Int64 = stage(state) >= 1 ? windowTick : maxTick
    return Swift.min(remaining, Swift.min(nextReminder, cap))
  }

  /// An unlock: the count starts over from `now`.
  public static func confirm(_ state: PresenceState, now: PresenceNow) -> PresenceState {
    var next = state
    next.intervalMs = state.effectiveIntervalMs
    next.usedMs = 0
    next.anchorElapsedMs = now.elapsedMs
    next.anchorBoot = now.boot
    next.anchorWallMs = now.wallMs
    next.remindedStage = 0
    return next
  }

  private static func saturatingAdd(_ a: Int64, _ b: Int64) -> Int64 {
    a > Int64.max - b ? Int64.max : a + b
  }
}
