/// The media quality Settings shows: what photos and videos are encoded at from now on.
public struct GetMediaQualityUseCase: NoParamsSyncUseCase {
  private let repository: any MediaQualityRepository

  public init(repository: any MediaQualityRepository) {
    self.repository = repository
  }

  public func callAsFunction() throws -> MediaQuality { try repository.quality() }
}

/// Chooses the media quality of the photos and videos prepared from now on: nyx-android's
/// `SetMediaQualityUseCase`.
public struct SetMediaQualityUseCase: SyncUseCase {
  private let repository: any MediaQualityRepository

  public init(repository: any MediaQualityRepository) {
    self.repository = repository
  }

  public func callAsFunction(_ quality: MediaQuality) throws {
    try repository.setQuality(quality)
  }
}
