/// The newest build whose update banner the user closed, so a build does not offer itself again
/// and only a newer one brings the banner back.
public protocol UpdateDismissals: Sendable {
  /// 0 while nothing was dismissed.
  func dismissedBuild() -> Int

  func dismiss(build: Int)
}
