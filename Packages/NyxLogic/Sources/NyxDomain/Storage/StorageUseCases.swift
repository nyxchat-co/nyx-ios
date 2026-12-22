import NyxFoundation

/// Total usage and the per-chat list, for the Storage screen: nyx-android's
/// `GetStorageUsageUseCase`.
public struct GetStorageUsageUseCase: Sendable {
  private let repository: any StorageRepository

  public init(repository: any StorageRepository) {
    self.repository = repository
  }

  public func callAsFunction() async throws -> StorageUsage {
    StorageUsage(totals: try await repository.totals(), chats: try await repository.chatUsages())
  }
}

/// One chat's usage, for its detail view; nil when the chat is gone: nyx-android's
/// `GetChatStorageUsageUseCase`.
public struct GetChatStorageUsageUseCase: Sendable {
  private let repository: any StorageRepository

  public init(repository: any StorageRepository) {
    self.repository = repository
  }

  public func callAsFunction(_ conversationId: String) async throws -> ChatStorageUsage? {
    try await repository.chatUsage(conversationId: conversationId)
  }
}

/// "Delete media older than...", for every chat or for one: nyx-android's
/// `DeleteOldMediaUseCase`.
public struct DeleteOldMediaUseCase: Sendable {
  private let repository: any StorageRepository
  private let clock: any NyxClock

  public init(repository: any StorageRepository, clock: any NyxClock) {
    self.repository = repository
    self.clock = clock
  }

  public func callAsFunction(_ age: MediaAge, conversationId: String? = nil) async throws
    -> MediaRemoval
  {
    try await repository.removeMedia(
      olderThan: age.cutoff(now: clock.currentTimeMillis), conversationId: conversationId)
  }
}

/// "Clear this chat on this phone".
public struct ClearChatOnThisPhoneUseCase: Sendable {
  private let repository: any StorageRepository

  public init(repository: any StorageRepository) {
    self.repository = repository
  }

  public func callAsFunction(_ conversationId: String) async throws -> ClearChatResult {
    try await repository.clearChat(conversationId: conversationId)
  }
}

public struct GetAutoDeletePeriodUseCase: Sendable {
  private let settings: any StorageSettings

  public init(settings: any StorageSettings) {
    self.settings = settings
  }

  public func callAsFunction() -> AutoDeletePeriod {
    settings.autoDeletePeriod()
  }
}

public struct SetAutoDeletePeriodUseCase: Sendable {
  private let settings: any StorageSettings
  private let scheduler: any StorageWorkScheduler

  public init(settings: any StorageSettings, scheduler: any StorageWorkScheduler) {
    self.settings = settings
    self.scheduler = scheduler
  }

  public func callAsFunction(_ period: AutoDeletePeriod) {
    settings.setAutoDeletePeriod(period)
    scheduler.refresh()
  }
}

/// One auto-delete pass; nil when the setting is off. The time of the last pass is kept only once
/// a pass ran to the end.
public struct RunAutoDeleteUseCase: Sendable {
  private let settings: any StorageSettings
  private let repository: any StorageRepository
  private let clock: any NyxClock

  public init(
    settings: any StorageSettings, repository: any StorageRepository, clock: any NyxClock
  ) {
    self.settings = settings
    self.repository = repository
    self.clock = clock
  }

  public func callAsFunction() async throws -> AutoDeleteResult? {
    let now = clock.currentTimeMillis
    guard let cutoff = settings.autoDeletePeriod().cutoff(now: now) else { return nil }
    let result = try await repository.autoDelete(olderThan: cutoff)
    settings.setLastAutoDeleteAt(now)
    return result
  }
}

/// What the banner says: how much Nyx itself uses.
public struct LowSpaceBanner: Sendable, Hashable {
  public var nyxBytes: Int64

  public init(nyxBytes: Int64) {
    self.nyxBytes = nyxBytes
  }
}

/// The banner to show now, or nil when there is enough space or the user dismissed it in the last
/// 7 days.
public struct GetLowSpaceBannerUseCase: Sendable {
  private let space: any FreeSpaceSource
  private let settings: any StorageSettings
  private let repository: any StorageRepository
  private let clock: any NyxClock

  public init(
    space: any FreeSpaceSource, settings: any StorageSettings, repository: any StorageRepository,
    clock: any NyxClock
  ) {
    self.space = space
    self.settings = settings
    self.repository = repository
    self.clock = clock
  }

  public func callAsFunction() async throws -> LowSpaceBanner? {
    if !LowSpacePolicy.isLow(freeBytes: space.freeBytes(), totalBytes: space.totalBytes()) {
      return nil
    }
    if LowSpacePolicy.isDismissed(
      dismissedAt: settings.lowSpaceDismissedAt(), now: clock.currentTimeMillis)
    {
      return nil
    }
    return LowSpaceBanner(nyxBytes: try await repository.totals().totalBytes)
  }
}

public struct DismissLowSpaceBannerUseCase: Sendable {
  private let settings: any StorageSettings
  private let clock: any NyxClock

  public init(settings: any StorageSettings, clock: any NyxClock) {
    self.settings = settings
    self.clock = clock
  }

  public func callAsFunction() {
    settings.setLowSpaceDismissedAt(clock.currentTimeMillis)
  }
}
