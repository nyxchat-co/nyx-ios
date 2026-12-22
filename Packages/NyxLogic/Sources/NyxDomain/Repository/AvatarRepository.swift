import CoreGraphics

/// Generates and caches deterministic avatar images.
public protocol AvatarRepository: Sendable {
  /// A deterministic avatar for `seed`, `size` pixels square: the same seed always gives the same
  /// avatar. Nil when generation fails.
  func generateAvatar(seed: String, size: Int) async throws -> CGImage?

  /// Clears the cached avatars to free memory.
  func clearCache()
}

extension AvatarRepository {
  /// `generateAvatar(seed:size:)` at Android's default size, 128 pixels.
  public func generateAvatar(seed: String) async throws -> CGImage? {
    try await generateAvatar(seed: seed, size: 128)
  }
}
