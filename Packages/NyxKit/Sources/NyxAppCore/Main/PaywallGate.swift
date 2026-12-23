import NyxDomain

/// The offer of a plan outside the setup step: the paywall opens at Home once, for a person whose
/// setup ended before plans were ever drawn (killed on the step, or no store then). Drawing the
/// plans on any paywall marks it seen, and so does Continue free.
struct SetupOffer {
  static let key = "pay_offer_seen"

  let preferences: any AutoDownloadPreferences
  let subscription: any SubscriptionService

  var isSeen: Bool { (try? preferences.getString(Self.key)) == "1" }

  func markSeen() {
    try? preferences.putString(Self.key, "1")
  }

  /// The store had no plans when the person met it, at the setup step or in Settings: once it has
  /// them, the banner of `PlansBackBannerViewModel` says so instead of this offer.
  static let missedKey = "pay_store_missed"

  var isMissed: Bool { (try? preferences.getString(Self.missedKey)) == "1" }

  func markMissed() {
    try? preferences.putString(Self.missedKey, "1")
  }

  func clearMissed() {
    try? preferences.putString(Self.missedKey, "0")
  }

  /// Whether setup ends on the subscription step. A status that does not come in time opens it:
  /// the step has a bound of its own. The read runs on a task that is not waited for, so a store
  /// that never answers cannot hold setup.
  func isSetupStep(within limit: Duration = .seconds(3)) async -> Bool {
    let (answers, answer) = AsyncStream<Bool>.makeStream()
    let read = Task { [subscription] in
      answer.yield(await subscription.status().wantsOffer)
    }
    let timer = Task {
      guard (try? await Task.sleep(for: limit)) != nil else { return }
      answer.yield(true)
    }
    defer {
      read.cancel()
      timer.cancel()
    }
    return await answers.first { _ in true } ?? true
  }

  /// Whether to open now: unseen, nothing held, and the store has plans to draw.
  func shouldOpen() async -> Bool {
    guard !isSeen, !isMissed, await subscription.status().wantsOffer else { return false }
    return !(await subscription.offers()).isEmpty
  }
}

/// Where a feature that needs a subscription goes: on, or to the paywall.
struct PaywallGate {
  let subscription: any SubscriptionService

  /// Runs `proceed` when the person may use the feature, and `paywall` when it needs a
  /// subscription they do not have.
  func pass(proceed: @MainActor () -> Void, paywall: @MainActor () -> Void) async {
    if await subscription.status().isGated { await paywall() } else { await proceed() }
  }
}
