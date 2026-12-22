public import NyxProtocol

/// Builds the preview of a link the user typed (`docs/protocols/whistles.md`, "Messages, receipts
/// and the ratchet"): nyx-android's `BuildLinkPreviewUseCase`.
///
/// The one gate in front of the fetcher: nothing is fetched in a whistle thread, where no preview
/// is ever built or shown, nothing is fetched while the setting is off or cannot be read, and
/// nothing is fetched while the system reports no network at all: the composer would otherwise
/// show a loading mark until the fetch timed out. Each answers nil; the system's report is a hint,
/// and the fetch itself still fails soft when it is wrong.
public struct BuildLinkPreviewUseCase: UseCase {
  /// - Property isWhistle: the draft is in a whistle thread.
  public struct Params: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    public let url: String
    public let isWhistle: Bool

    public init(url: String, isWhistle: Bool) {
      self.url = url
      self.isWhistle = isWhistle
    }

    // Fixed text only: the address is what this app keeps out of logs
    public var description: String { "Params(isWhistle=\(isWhistle))" }
    public var debugDescription: String { description }
  }

  private let setting: any LinkPreviewSettingRepository
  private let source: any LinkPreviewSource
  private let network: any NetworkConnectivityRepository

  public init(
    setting: any LinkPreviewSettingRepository, source: any LinkPreviewSource,
    network: any NetworkConnectivityRepository
  ) {
    self.setting = setting
    self.source = source
    self.network = network
  }

  public func callAsFunction(_ params: Params) async throws -> LinkPreview? {
    if params.isWhistle { return nil }
    // Fails closed: a setting that cannot be read is no consent to load a page.
    guard (try? setting.isEnabled()) == true else { return nil }
    if network.networkStatus == .noConnection { return nil }
    return try await source.fetch(params.url)
  }
}

/// Whether this phone builds link previews of the links the user sends; off until they turn it
/// on.
public struct GetLinkPreviewEnabledUseCase: NoParamsSyncUseCase {
  private let repository: any LinkPreviewSettingRepository

  public init(repository: any LinkPreviewSettingRepository) {
    self.repository = repository
  }

  public func callAsFunction() throws -> Bool { try repository.isEnabled() }
}

/// Turns link previews of the links the user sends on or off: nyx-android's
/// `SetLinkPreviewEnabledUseCase`.
public struct SetLinkPreviewEnabledUseCase: SyncUseCase {
  private let repository: any LinkPreviewSettingRepository

  public init(repository: any LinkPreviewSettingRepository) {
    self.repository = repository
  }

  public func callAsFunction(_ enabled: Bool) throws {
    try repository.setEnabled(enabled)
  }
}
