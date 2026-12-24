/// The month the mediator says is current, and when the next month's tokens are taken from, as the
/// AUTH ACK's `pay` member gives them.
public struct PayWindow: Sendable, Equatable {
  public let epoch: PayEpoch
  public let nextFromMillis: Int64

  public init(epoch: PayEpoch, nextFromMillis: Int64) {
    self.epoch = epoch
    self.nextFromMillis = nextFromMillis
  }

  public init?(epoch: String, nextFrom: String) {
    guard let epoch = PayEpoch(id: epoch), let from = PayEpoch.startOfDay(nextFrom) else {
      return nil
    }
    self.init(epoch: epoch, nextFromMillis: from)
  }

  /// The window by the mediator's clock when this phone's says `now`: that of the month after once
  /// its time has come, whatever this phone's own clock says. Any other month is a phone clock that
  /// was set meanwhile, and so is one with no `aheadMillis`, how far this phone's clock ran ahead.
  public func at(_ now: Int64, aheadMillis: Int64?) -> PayWindow {
    guard let aheadMillis, PayEpoch(unixMillis: now - aheadMillis) == epoch.next else {
      return self
    }
    return PayWindow(
      epoch: epoch.next, nextFromMillis: epoch.next.next.startMillis - PayEpoch.earlyMillis)
  }
}

/// One batch to ask the issuer for.
public struct PayIssueStep: Sendable, Equatable {
  public let epoch: PayEpoch
  /// How long to wait before the request: nothing for a first activation or a request that
  /// was already sent, a random time up to 6 hours for a renewal.
  public let delayMillis: Int64

  public init(epoch: PayEpoch, delayMillis: Int64) {
    self.epoch = epoch
    self.delayMillis = delayMillis
  }
}

/// Which batches the wallet lacks, and when to ask for them.
public enum PayIssuePlanner {
  /// The longest wait before the request of a renewal, so that the month's first requests do not
  /// all reach the issuer together.
  public static let renewalSpreadMillis: Int64 = 6 * 3_600_000

  /// How long an epoch is held after `too_early`: 6 to 12 hours, which is the renewal spread and
  /// a draw within it.
  public static func notYetDelay(jitter: (ClosedRange<Int64>) -> Int64) -> Int64 {
    renewalSpreadMillis + jitter(0...renewalSpreadMillis)
  }

  /// When the tokens of the month after `current` are taken: the session's date, else 7 days
  /// before the month starts.
  public static func nextOpensMillis(window: PayWindow?, current: PayEpoch) -> Int64 {
    window?.nextFromMillis ?? current.next.startMillis - PayEpoch.earlyMillis
  }

  /// How long to wait before the marks of this month are put on the next one: a random time up to
  /// 6 hours, as a renewal's request, unless a batch for the next month was just asked for after
  /// such a wait.
  public static func renewalFundingDelay(
    jitter: (ClosedRange<Int64>) -> Int64, alreadyWaited: Bool
  ) -> Int64 {
    alreadyWaited ? 0 : jitter(0...renewalSpreadMillis)
  }

  /// The steps to take at `now`, in the order to take them.
  ///
  /// - Parameters:
  ///   - window: what the session says, or nil to read the month off the clock.
  ///   - batched: the epochs the wallet has a batch for, spent or not.
  ///   - pending: the epochs with a request stored and no answer yet.
  ///   - renewal: whether the wallet had a batch before, so that a new one is a renewal and not
  ///     the first activation.
  ///   - jitter: a random whole number in the range.
  public static func steps(
    now: Int64, window: PayWindow?, batched: Set<PayEpoch>, pending: Set<PayEpoch>, renewal: Bool,
    jitter: (ClosedRange<Int64>) -> Int64
  ) -> [PayIssueStep] {
    let current = window?.epoch ?? PayEpoch(unixMillis: now)
    let nextOpens = nextOpensMillis(window: window, current: current)
    var epochs = [current]
    if now >= nextOpens { epochs.append(current.next) }
    return epochs.filter { !batched.contains($0) }.map { epoch in
      let sent = pending.contains(epoch)
      // A month that has started is asked for at once: the spread is for the early batch
      let delay = renewal && !sent && now < epoch.startMillis ? jitter(0...renewalSpreadMillis) : 0
      return PayIssueStep(epoch: epoch, delayMillis: delay)
    }
  }
}
