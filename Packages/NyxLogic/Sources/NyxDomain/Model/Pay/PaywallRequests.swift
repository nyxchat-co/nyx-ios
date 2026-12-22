import Foundation
import os

/// Why the paywall opens, so it can say what the person tried to do.
public enum PaywallReason: String, Sendable, Hashable {
  /// The last step of setup, before Home.
  case setup
  /// The first arrival at Home, when setup was left before plans were drawn.
  case arrival
  case group
  case call
  /// A first contact the mediator refused for want of a token: one of the two needs a
  /// subscription.
  case contact
  /// The person opened the plan in Settings.
  case settings
  /// The plan held is swapped for another one.
  case change
  /// A linked device, which has no purchase of its own: the account's covers it.
  case linked
}

/// Where the parts of the app that find out a subscription is needed meet the screen that opens
/// the paywall.
///
/// A part that has to open the paywall by itself calls `request`; the one consumer of `requests`
/// decides whether it opens. The screen reads the reason once, with `take`.
public final class PaywallRequests: Sendable {
  private struct State {
    var pending: PaywallReason?
    var consumer: AsyncStream<PaywallReason>.Continuation?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// Asks the paywall to open for `reason`. Nothing happens while no one listens.
  public func request(_ reason: PaywallReason) {
    state.withLock { $0.consumer }?.yield(reason)
  }

  /// The requests, for the one consumer; a new call replaces the old one.
  public func requests() -> AsyncStream<PaywallReason> {
    let (stream, continuation) = AsyncStream<PaywallReason>.makeStream()
    state.withLock {
      $0.consumer?.finish()
      $0.consumer = continuation
    }
    return stream
  }

  /// Keeps `reason` for the paywall screen that opens next.
  public func setPending(_ reason: PaywallReason) {
    state.withLock { $0.pending = reason }
  }

  /// The reason kept for the screen that is opening; the plan in Settings has none.
  public func take() -> PaywallReason {
    state.withLock { current in
      defer { current.pending = nil }
      return current.pending ?? .settings
    }
  }
}
