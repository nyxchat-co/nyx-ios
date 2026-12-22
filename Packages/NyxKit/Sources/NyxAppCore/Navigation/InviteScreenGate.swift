/// When a share that waits for a conversation opens the picker: nyx-android's
/// `shouldOpenShareTarget`.
public enum ShareTargetGate {
  /// Whether a waiting share opens "Share to" now: only past onboarding and the lock, where
  /// `route` is a post-onboarding one, and never from the picker itself.
  public static func shouldOpen(shareWaiting: Bool, route: String?) -> Bool {
    guard shareWaiting, let route else { return false }
    return Destinations.postOnboardingRoutes.contains(route) && route != Destinations.shareTarget
  }
}
